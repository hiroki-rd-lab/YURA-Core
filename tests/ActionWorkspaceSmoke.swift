import Darwin
import Foundation

@MainActor
private final class ActionSmokePlanner: EngineAdapter {
    let id: EngineID = .local
    var calls = 0

    func models() async throws -> [EngineModel] {
        [.init(id: "fixture", title: "Fixture")]
    }

    func run(prompt: String, model: String, onUpdate: @escaping (EngineUpdate) -> Void) async throws -> String {
        calls += 1
        return """
        [{"tool":"folder.create","args":{"path":"資料"}},
         {"tool":"file.create","args":{"path":"資料/観察.md","text":"# 観察記録"}}]
        """
    }

    func cancel() {}
}

@main
enum ActionWorkspaceSmoke {
    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    @MainActor
    static func main() async throws {
        let files = FileManager.default
        guard let canonical = realpath(files.temporaryDirectory.path, nil) else {
            throw Failure(description: "could not resolve temporary directory")
        }
        defer { free(canonical) }
        let home = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appendingPathComponent("yura-action-smoke-\(UUID())", isDirectory: true)
        try files.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: home) }
        let workspace = WorkspaceTools(root: home.appendingPathComponent("workspace", isDirectory: true))
        try workspace.prepare()
        try verifyBoundary(workspace, home: home)
        print("PASS file contents and SHA, read/write traversal, symbolic links, hard links, no overwrite, stale revision")
        try await verifyQueue(workspace, home: home)
        print("PASS offline simulated planning, exact per-step approval, queue, cancellation, artifact verification, restart journal")
    }

    private static func check(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
        guard try condition() else { throw Failure(description: label) }
    }

    private static func rejects(_ expected: WorkspaceError, _ label: String, _ operation: () throws -> Void) throws {
        do {
            try operation()
        } catch let error as WorkspaceError {
            try check(error == expected, "\(label): expected \(expected), got \(error)")
            return
        }
        throw Failure(description: "\(label): was allowed")
    }

    private static func verifyBoundary(_ workspace: WorkspaceTools, home: URL) throws {
        let files = FileManager.default
        let outside = home.appendingPathComponent("outside", isDirectory: true)
        let sentinel = outside.appendingPathComponent("sentinel.md")
        try files.createDirectory(at: outside, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Data("outside sentinel".utf8).write(to: sentinel)
        let escapingPaths = [sentinel.path, "../outside/sentinel.md", "missing/../../outside/sentinel.md", "../outside/new.md"]
        for path in escapingPaths {
            try rejects(.invalidPath, "outside read") { _ = try workspace.read(path: path) }
            try rejects(.invalidPath, "outside write") { _ = try workspace.create(path: path, text: "changed") }
        }
        try rejects(.invalidPath, "outside list") { _ = try workspace.list(path: "../outside") }
        try rejects(.invalidPath, "outside search") { _ = try workspace.search(query: "sentinel", path: "../outside") }
        try rejects(.invalidPath, "outside mkdir") { _ = try workspace.createDirectory(path: "../outside/new") }

        let directoryLink = workspace.root.appendingPathComponent("folder-link")
        try files.createSymbolicLink(at: directoryLink, withDestinationURL: outside)
        try files.createSymbolicLink(at: workspace.root.appendingPathComponent("file-link.md"), withDestinationURL: sentinel)
        try files.linkItem(at: sentinel, to: workspace.root.appendingPathComponent("hard-link.md"))
        try rejects(.forbidden, "directory symlink read") { _ = try workspace.read(path: "folder-link/sentinel.md") }
        try rejects(.forbidden, "directory symlink write") { _ = try workspace.create(path: "folder-link/new.md", text: "changed") }
        try rejects(.forbidden, "directory symlink mkdir") { _ = try workspace.createDirectory(path: "folder-link/new") }
        try rejects(.forbidden, "root configured as symlink") { try WorkspaceTools(root: directoryLink).prepare() }
        try rejects(.forbidden, "file symlink read") { _ = try workspace.read(path: "file-link.md") }
        try rejects(.exists, "file symlink destination") { _ = try workspace.create(path: "file-link.md", text: "changed") }
        try rejects(.forbidden, "hard link read") { _ = try workspace.read(path: "hard-link.md") }
        try rejects(.exists, "hard link destination") { _ = try workspace.create(path: "hard-link.md", text: "changed") }
        try check(try workspace.list().isEmpty, "a link leaked into file listing")
        try check(try workspace.search(query: "sentinel").isEmpty, "search followed a forbidden link")
        try check(try Data(contentsOf: sentinel) == Data("outside sentinel".utf8), "outside fixture changed")
        try check(try files.contentsOfDirectory(atPath: outside.path) == ["sentinel.md"], "outside file or folder created")

        let original = try workspace.create(path: "origin.md", text: "# Before\n")
        try check(try workspace.read(path: original.path).sha256 == original.sha256, "created hash mismatch")
        try check(try workspace.search(query: "Before").map(\.path) == [original.path], "in-scope search missed file")
        try rejects(.exists, "ordinary overwrite") { _ = try workspace.create(path: original.path, text: "wrong") }
        let edit = try workspace.prepareEdit(path: original.path, expectedSHA256: original.sha256, text: "# Revision\n")
        let revision = try workspace.applyEdit(edit)
        try check(try workspace.read(path: revision.path).text == "# Revision\n", "revision content mismatch")
        try check(try workspace.read(path: original.path).text == "# Before\n", "revision replaced the source")
        try rejects(.exists, "replaying immutable revision") { _ = try workspace.applyEdit(edit) }

        let stale = try workspace.prepareEdit(path: original.path, expectedSHA256: original.sha256, text: "stale draft")
        let forged = WorkspaceEdit(id: stale.id, sourcePath: original.path, sourceSHA256: original.sha256,
                                  destinationPath: "../outside/new.md", text: "changed")
        try rejects(.invalidPath, "mismatched revision destination") { _ = try workspace.applyEdit(forged) }
        try Data("# Mutate\n".utf8).write(to: workspace.root.appendingPathComponent(original.path))
        try rejects(.changed, "source changed between preview and apply") { _ = try workspace.applyEdit(stale) }
        try check(!files.fileExists(atPath: workspace.root.appendingPathComponent(stale.destinationPath).path), "stale revision was published")
        try check(try files.contentsOfDirectory(atPath: workspace.root.path).allSatisfy { !$0.hasPrefix(".yura-stage-") },
                  "publish failure left a staging file")
    }

    @MainActor
    private static func verifyQueue(_ workspace: WorkspaceTools, home: URL) async throws {
        let planner = ActionSmokePlanner()
        let router = EngineRouter([planner])
        await router.refresh(.local)
        let journal = home.appendingPathComponent("actions.json")
        func coordinator() -> ActionCoordinator {
            .init(root: workspace.root, journalURL: journal, router: router, preferences: { .init(engine: .local) },
                  memory: { _, _ in throw Failure(description: "unexpected memory call") })
        }
        let actions = coordinator()
        actions.load()
        try check(actions.available, "could not initialize coordinator")
        actions.onIdle = { [weak actions] in actions?.advance() }
        let initialCount = actions.jobs.count
        actions.submit(.init(tool: .create, args: ["path": "../outside/new.md", "text": "changed"]))
        try check(actions.jobs.count == initialCount && !actions.notice.isEmpty, "outside operation reached the queue")

        actions.submit("観察記録のフォルダと資料を作成")
        actions.submit(.init(tool: .create, args: ["path": "queued.md", "text": "queued contents"]))
        let first = actions.jobs[initialCount]
        let second = actions.jobs[initialCount + 1]
        actions.advance()
        try await wait("local plan approval") { actions.jobs[initialCount].status == .awaitingApproval }
        let plan = actions.jobs[initialCount]
        try check(planner.calls == 1 && plan.engine == .local && plan.steps.count == 2, "unexpected planner, model, or steps")
        try check(plan.steps[1].status == .waiting, "second step already advanced")
        try rejects(.notFound, "plan without approval") { _ = try workspace.list(path: "資料") }
        actions.approve(first.id, stepID: second.steps[0].id)
        actions.approve(first.id, stepID: plan.steps[1].id)
        actions.advance()
        try check(actions.jobs[initialCount].status == .awaitingApproval, "approval matched a different task or a later step")
        actions.approve(first.id, stepID: plan.steps[0].id)
        actions.approve(second.id, stepID: second.steps[0].id)
        actions.advance()
        try await wait("queued filesystem execution") {
            actions.jobs[initialCount].steps[0].status == .completed && actions.jobs[initialCount + 1].status == .completed
        }
        try check(actions.jobs[initialCount].steps[1].status == .awaitingApproval, "remaining step lacked individual approval")
        try rejects(.notFound, "only first step approved") { _ = try workspace.read(path: "資料/観察.md") }
        try check(try workspace.read(path: "queued.md").text == "queued contents", "another task did not complete in the queue")
        actions.approve(first.id, stepID: plan.steps[0].id)
        try check(actions.jobs[initialCount].status == .awaitingApproval, "old approval was replayed")
        actions.approve(first.id, stepID: plan.steps[1].id)
        actions.advance()
        try await wait("approved plan completed") { actions.jobs[initialCount].status == .completed && !actions.isBusy }
        try check(try workspace.read(path: "資料/観察.md").text == "# 観察記録", "plan artifact content mismatch")
        try check(actions.artifact(first.id, stepID: plan.steps[1].id)?.lastPathComponent == "観察.md", "verified artifact missing")

        actions.submit(.init(tool: .create, args: ["path": "cancelled.md", "text": "not approved"]))
        let cancelled = actions.jobs.last!
        actions.cancel(cancelled.id)
        try check(actions.jobs.last?.status == .interrupted, "awaiting operation was not cancelled")
        try rejects(.notFound, "cancelled file absent") { _ = try workspace.read(path: "cancelled.md") }
        actions.submit(.init(tool: .create, args: ["path": "pending.md", "text": "not approved"]))
        let restored = coordinator()
        restored.load()
        try check(restored.available && restored.jobs[initialCount].status == .completed, "completed journal was not restored")
        try check(restored.jobs.last?.status == .interrupted, "restart did not interrupt operation awaiting approval")
        try check(restored.artifact(first.id, stepID: plan.steps[1].id)?.lastPathComponent == "観察.md", "artifact history did not survive restart")
        try rejects(.notFound, "restart did not execute pending work") { _ = try workspace.read(path: "pending.md") }
    }

    private static func wait(_ label: String, until condition: @MainActor () -> Bool) async throws {
        for _ in 0..<100 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(description: "Timed out: \(label)")
    }
}
