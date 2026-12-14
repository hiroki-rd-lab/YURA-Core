import Foundation

@main
enum CollectiveMacSmoke {
    struct Check: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    @MainActor
    static func main() async {
        do { try await run() } catch {
            print("FAIL \(error.localizedDescription)")
            exit(1)
        }
    }

    @MainActor
    static func run() async throws {
        let args = CommandLine.arguments
        guard args.count == 5, let sourceID = UUID(uuidString: args[4]) else { throw Check(text: "Pass mode, scratch directory, seed archive and source UUID.") }
        let scratch = URL(fileURLWithPath: args[2], isDirectory: true)
        let archiveRoot = scratch.appendingPathComponent("Research Lab", isDirectory: true)
        let journal = scratch.appendingPathComponent("Collective", isDirectory: true)
        let fs = FileManager.default
        if !fs.fileExists(atPath: scratch.path) {
            try fs.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try fs.copyItem(at: URL(fileURLWithPath: args[3]), to: archiveRoot)
        }
        let runtime = CollectiveRuntime(folder: journal)
        try runtime.load()
        try proveBoundaries(scratch)
        let ollama = OllamaService()
        let router = EngineRouter([OllamaEngine(service: ollama)])
        defer {
            let usage = ollama.usage
            func measured(_ value: Int64?) -> String { value.map(String.init) ?? "unavailable" }
            print("OLLAMA done=\(usage.completions) input_tokens=\(measured(usage.inputTokens)) output_tokens=\(measured(usage.outputTokens)) inference_ns=\(measured(usage.inferenceNanoseconds)) total_ns=\(measured(usage.totalNanoseconds))")
        }
        await router.refresh(.local)
        guard router.inventory.contains(where: { $0.id == .local && $0.status == .ready }) else { throw Check(text: "Ollama not ready") }
        let lab = ResearchLab(archive: ResearchArchive(root: archiveRoot), router: router, preferences: { .init() }, interests: { [] }, canStart: { true })
        lab.collective = runtime
        lab.load()
        let mode = args[1]
        let auto = mode == "autonomous"
        lab.configure(.init(mode: auto ? .autonomous : .manual, trigger: .interval, startHour: 0, endHour: 24,
                            intervalMinutes: 1, dailyLimit: 20, minutesLimit: 8, modelCallsLimit: 30, storageMB: 100,
                            allowBattery: true, modelPolicy: "local", localModel: "qwen3.5:9b", notifications: "off",
                            collectiveEnabled: auto))
        switch mode {
        case "seed-interrupted":
            try lab.startOrganization(goal: "試験用資料を整理する",
                source: "格子を24×24で初期化した。\n基準と対照を同じシードで再現した。\n更新1回目に差が観測された。")
            for _ in 0..<500 {
                try await Task.sleep(for: .milliseconds(100))
                if let project = runtime.state.projects.last, project.status == .running,
                   let plan = runtime.task(projectID: project.id, key: "outline"), plan.status == .completed,
                   let running = runtime.task(projectID: project.id, key: "groups"), running.status == .running {
                    print("SEED \(project.id) \(plan.id) \(running.id)")
                    try lab.pauseCollective(project.id)
                    while lab.isBusy { try await Task.sleep(for: .milliseconds(30)) }
                    guard runtime.project(project.id)?.status == .paused else { throw Check(text: "Pause was not saved") }
                    return
                }
            }
            throw Check(text: "Could not observe real model task in flight")
        case "resume":
            guard let id = runtime.state.projects.last?.id, runtime.project(id)?.status == .paused else {
                throw Check(text: "Restart did not persistently pause the unfinished task")
            }
            try lab.resumeCollective(id)
        case "reverify":
            lab.startCollective(topic: "保存された式から観測時点と計算の根拠を再検証する", parentID: sourceID)
        case "autonomous":
            lab.startMonitoring()
        case "organization":
            try lab.startOrganization(goal: "実験メモを分類する",
                source: "格子を24×24で初期化した。\n基準と対照を同じシードで再現した。\n更新1回目に差が観測された。")
        default: throw Check(text: "Unsupported mode")
        }
        defer { lab.shutdown() }
        let priorCompleted = Set(runtime.state.projects.filter { $0.status == .completed }.map(\.id))
        for _ in 0..<940 {
            try await Task.sleep(for: .milliseconds(250))
            guard let latest = runtime.state.projects.last, !priorCompleted.contains(latest.id) else { continue }
            if latest.status == .failed || latest.status == .paused {
                throw Check(text: latest.reason ?? "\(latest.status)")
            }
            guard latest.status == .completed else { continue }
            let tasks = runtime.state.tasks.filter { $0.projectID == latest.id }
            guard Set(tasks.map(\.role)).isSuperset(of: [.researcher, .engineer, .verifier, .orchestrator]),
                  tasks.allSatisfy({ $0.status == .completed && $0.output != nil }) else { throw Check(text: "Role or output missing") }
            if mode == "reverify" {
                let audit = try ScientificJSON.decode(CollectiveVerification.self, tasks.first { $0.key == "verify" }?.output ?? "")
                guard audit.earlyDifferenceSteps == [1, 2], audit.reportMatches == true, !audit.hasFloorOperation,
                      tasks.contains(where: { $0.key == "recheck" }),
                      runtime.state.messages.contains(where: { $0.projectID == latest.id && $0.kind == .problem }),
                      runtime.state.messages.contains(where: { $0.projectID == latest.id && $0.kind == .revisionRequested }),
                      (lab.project(latest.researchID!)?.assets.contains(where: { $0.title == "観測時点の修正後の再実験" }) ?? false) else {
                    throw Check(text: "Threshold regression, textual contradiction, or rerun not recorded")
                }
            }
            if mode == "resume" {
                guard tasks.first(where: { $0.key == "outline" })?.attempts == 1,
                      tasks.first(where: { $0.key == "groups" })?.attempts == 2 else { throw Check(text: "Completed task reran or same ID not resumed") }
            }
            if mode == "organization" || mode == "resume" {
                guard latest.summary?.contains("更新1回目に差が観測された。") == true else { throw Check(text: "Source coverage failed") }
            }
            print("PASS \(mode) \(latest.id) \(latest.researchID?.uuidString ?? "")")
            print("TASKS \(tasks.map { "\($0.key):\($0.model ?? "native"):\(Int($0.elapsedSeconds))s:\($0.modelCalls)" }.joined(separator: ", "))")
            print("METRICS \(latest.researchID.flatMap { lab.project($0)?.runMetrics }.map(String.init(describing:)) ?? "see task duration")")
            return
        }
        throw Check(text: "Timed out: \(lab.state.schedule.reason) \(runtime.state.projects.last?.reason ?? "")")
    }

    @MainActor
    private static func proveBoundaries(_ scratch: URL) throws {
        let security = CollectiveRuntime(folder: scratch.appendingPathComponent("Boundary-" + UUID().uuidString))
        try security.load()
        let project = try security.createProject(kind: .organization, goal: "境界")
        do {
            _ = try security.delegate(projectID: project, key: "outside", title: "非許可", role: .researcher,
                                      capability: .archiveRead, input: "untrusted")
            throw Check(text: "Unauthorized read grant")
        } catch CollectiveFailure.agent {}
        let parent = try security.delegate(projectID: project, key: "plan", title: "先行", role: .researcher,
                                           capability: .localInference, input: "fixture")
        let child = try security.delegate(projectID: project, key: "verify", title: "後続", role: .verifier,
                                           capability: .experiment, input: "fixture", dependencies: [parent.id])
        do {
            try security.start(child.id)
            throw Check(text: "Dependency bypassed")
        } catch CollectiveFailure.dependency {}
        do {
            try security.start(parent.id, engine: "codex", model: "external")
            throw Check(text: "External engine accepted")
        } catch CollectiveFailure.invalid {}
        try security.stop(true)
        do {
            try security.start(parent.id, engine: "local", model: "fixture")
            throw Check(text: "Emergency stop bypassed")
        } catch CollectiveFailure.stopped {}
        print("PASS permission, dependency, egress and emergency-stop boundaries")
    }
}
