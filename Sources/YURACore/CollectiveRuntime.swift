import Foundation

enum CollectiveRole: String, Codable, CaseIterable { case orchestrator, researcher, engineer, verifier, custom }
enum CollectiveAgentStatus: String, Codable { case enabled, disabled, paused, retired }
enum CollectiveKind: String, Codable { case research, organization }
enum CollectiveStatus: String, Codable { case queued, running, paused, completed, failed, ended }
enum CollectiveCapability: String, Codable, CaseIterable { case localInference, experiment, archiveRead, projectWrite }
enum CollectiveConfidence: String, Codable { case unverified, model, observed, verified }
enum CollectiveMessageKind: String, Codable { case assignment, result, verification, revisionRequested, completion, failure, approval, question, answer, problem, status }

struct CollectiveArtifact: Codable {
    let title: String
    let reference: String
    var source: String? = nil
    let author: String
    var createdAt = Date()
    var confidence: CollectiveConfidence = .unverified
}

struct CollectiveAgent: Codable, Identifiable {
    let id: String
    var name: String
    var role: CollectiveRole
    var specialty: String? = nil
    var instructions = ""
    var privateNote: String? = nil
    var engine = "local"
    var model = ""
    var permissions: [CollectiveCapability]
    var status: CollectiveAgentStatus = .enabled

    static let builtIns: [Self] = [
        .init(id: "yura", name: "YURA", role: .orchestrator, permissions: [.archiveRead, .projectWrite]),
        .init(id: "researcher", name: "Researcher", role: .researcher, permissions: [.localInference]),
        .init(id: "engineer", name: "Engineer", role: .engineer, permissions: [.localInference, .experiment]),
        .init(id: "verifier", name: "Verifier", role: .verifier, permissions: [.experiment, .archiveRead])
    ]
}

struct CollectiveProject: Codable, Identifiable {
    var id = UUID()
    let kind: CollectiveKind
    let goal: String
    let researchID: UUID?
    var source: String? = nil
    var status: CollectiveStatus = .queued
    var reason: String? = nil
    var summary: String? = nil
    var createdAt = Date()
    var updatedAt = Date()
}

struct CollectiveTask: Codable, Identifiable {
    var id = UUID()
    let projectID: UUID
    let key: String
    let title: String
    var agentID: String
    let role: CollectiveRole
    let capability: CollectiveCapability
    let dependencies: [UUID]
    let parentTaskID: UUID?
    let input: String
    var attachments: [CollectiveArtifact]
    var status: CollectiveStatus = .queued
    var output: String? = nil
    var artifacts: [CollectiveArtifact] = []
    var error: String? = nil
    var attempts = 0
    var modelCalls = 0
    var elapsedSeconds = 0.0
    var engine: String? = nil
    var model: String? = nil
    var resource: ResearchResources? = nil
    var startAt: Date? = nil
    var createdAt = Date()
    var updatedAt = Date()
}

struct CollectiveMessage: Codable, Identifiable {
    var id = UUID()
    let projectID: UUID
    let taskID: UUID?
    let researchID: UUID?
    let sender: String
    let recipient: String
    let kind: CollectiveMessageKind
    let content: String
    let attachments: [CollectiveArtifact]
    var requiresResponse = false
    let approval: String
    var createdAt = Date()
}

struct CollectiveSnapshot: Codable {
    var version = 1
    var agents = CollectiveAgent.builtIns
    var projects: [CollectiveProject] = []
    var tasks: [CollectiveTask] = []
    var messages: [CollectiveMessage] = []
    var stopped = false
    var notice: String?
}

enum CollectiveFailure: LocalizedError, Equatable {
    case invalid, unavailable, bounds, stopped, agent, dependency, busy, output
    var errorDescription: String? {
        switch self {
        case .invalid: CoreL10n.text(ja: "協調の操作・権限または入力を確認できません。", en: "Invalid collective action, permissions, or input.")
        case .unavailable: CoreL10n.text(ja: "協調のローカル台帳を開けません。", en: "Collective local journal is unavailable.")
        case .bounds: CoreL10n.text(ja: "協調の試行回数または保存上限に達しました。", en: "Collective attempt or storage bound reached.")
        case .stopped: CoreL10n.text(ja: "協調の緊急停止中です。", en: "Collective runtime is stopped.")
        case .agent: CoreL10n.text(ja: "必要な役割・権限を持つ有効な担当がいません。", en: "No enabled agent has the required role and permissions.")
        case .dependency: CoreL10n.text(ja: "先行作業が完了していません。", en: "Prerequisite collective tasks are incomplete.")
        case .busy: CoreL10n.text(ja: "ほかの作業が実行中です。", en: "Another collective task is currently running.")
        case .output: CoreL10n.text(ja: "担当が返した資料を検証できませんでした。", en: "Could not verify the artifact returned by the agent.")
        }
    }
}

/// Only the host creates edges and dispatches capabilities. The journal contains inert data.
@MainActor
final class CollectiveRuntime {
    private let folder: URL
    private(set) var state = CollectiveSnapshot()
    private(set) var available = false
    var onChange: (() -> Void)?

    init(folder: URL) { self.folder = folder }

    func load() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let properties = try folder.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard properties.isDirectory == true, properties.isSymbolicLink != true else { throw CollectiveFailure.unavailable }
        let url = folder.appendingPathComponent("journal.json")
        if FileManager.default.fileExists(atPath: url.path) {
            let properties = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard properties.isSymbolicLink != true, properties.isRegularFile == true, (properties.fileSize ?? 0) <= 32_000_000 else {
                throw CollectiveFailure.unavailable
            }
            state = try JSONDecoder().decode(CollectiveSnapshot.self, from: Data(contentsOf: url))
            guard state.version == 1 else { throw CollectiveFailure.unavailable }
        }
        var restored = state
        for index in restored.projects.indices where restored.projects[index].status == .running {
            restored.projects[index].status = .paused
            restored.projects[index].reason = "再起動前に処理が中断されました。完了済みの担当結果を保持しています。"
        }
        for index in restored.tasks.indices where restored.tasks[index].status == .running {
            restored.tasks[index].status = .paused
            restored.tasks[index].startAt = nil
            restored.tasks[index].error = "再起動前に処理が中断されました。"
        }
        try save(restored)
        available = true
    }

    var presentation: CollectiveSnapshot {
        var snapshot = state
        let recentIDs = Set(snapshot.projects.suffix(24).map(\.id))
        snapshot.projects = snapshot.projects.filter { recentIDs.contains($0.id) || [.queued, .running, .paused, .failed].contains($0.status) }
        let ids = recentIDs.union(snapshot.projects.filter { $0.status == .running }.map(\.id))
        snapshot.tasks = snapshot.tasks.filter { ids.contains($0.projectID) }
        snapshot.messages = Array(snapshot.messages.filter { ids.contains($0.projectID) }.suffix(130))
        if !available { snapshot.notice = CollectiveFailure.unavailable.localizedDescription }
        return snapshot
    }

    func note(_ error: any Error) {
        state.notice = error.localizedDescription
        onChange?()
    }

    func project(forResearch id: UUID) -> CollectiveProject? { state.projects.first { $0.researchID == id } }
    func project(_ id: UUID) -> CollectiveProject? { state.projects.first { $0.id == id } }
    func task(projectID: UUID, key: String) -> CollectiveTask? { state.tasks.first { $0.projectID == projectID && $0.key == key } }
    func agent(_ id: String) -> CollectiveAgent? { state.agents.first { $0.id == id } }

    func createProject(kind: CollectiveKind, goal: String, researchID: UUID? = nil, source: String? = nil) throws -> UUID {
        guard !state.stopped else { throw CollectiveFailure.stopped }
        guard !goal.isEmpty, goal.utf8.count <= 2_000, (source?.utf8.count ?? 0) <= 12_000,
              state.projects.count < 1_000 else { throw CollectiveFailure.bounds }
        if let researchID, let existing = project(forResearch: researchID) { return existing.id }
        let project = CollectiveProject(kind: kind, goal: goal, researchID: researchID, source: source)
        try update { $0.projects.append(project) }
        return project.id
    }

    func delegate(projectID: UUID, key: String, title: String, role: CollectiveRole, capability: CollectiveCapability,
                  input: String, dependencies: [UUID] = [], attachments: [CollectiveArtifact] = [],
                  parentTaskID: UUID? = nil) throws -> CollectiveTask {
        if var prior = task(projectID: projectID, key: key) {
            if [.queued, .paused, .failed].contains(prior.status), agent(prior.agentID)?.status == .retired,
               let project = project(projectID),
               let replacement = state.agents.first(where: { $0.role == prior.role && $0.status == .enabled && $0.permissions.contains(prior.capability) }) {
                prior.agentID = replacement.id
                try update {
                    Self.editTask(&$0, prior.id) { $0.agentID = replacement.id }
                    Self.append(&$0, project: project, task: prior.id, from: "yura", to: replacement.id, kind: .assignment,
                                content: "登録解除された担当から、保存済みの作業を引き継ぎます。", attachments: prior.attachments)
                }
            }
            return prior
        }
        guard !state.stopped else { throw CollectiveFailure.stopped }
        guard let project = project(projectID), [.queued, .running].contains(project.status),
              input.utf8.count <= 32_000, dependencies.count <= 12, key.utf8.count <= 80,
              Set(dependencies).count == dependencies.count,
              dependencies.allSatisfy({ id in state.tasks.contains { $0.id == id && $0.projectID == projectID } }),
              parentTaskID.map({ dependencies.contains($0) }) ?? true else { throw CollectiveFailure.invalid }
        guard let member = state.agents.first(where: { $0.role == role && $0.status == .enabled && $0.permissions.contains(capability) }),
              Self.ceiling(role).contains(capability) else { throw CollectiveFailure.agent }
        let task = CollectiveTask(projectID: projectID, key: key, title: title, agentID: member.id, role: role,
                                  capability: capability, dependencies: dependencies, parentTaskID: parentTaskID,
                                  input: input, attachments: attachments)
        try update {
            guard $0.tasks.filter({ $0.projectID == projectID }).count < 14 else { throw CollectiveFailure.bounds }
            $0.tasks.append(task)
            Self.append(&$0, project: project, task: task.id, from: "yura", to: member.id, kind: .assignment,
                        content: title, attachments: attachments, requiresResponse: true)
        }
        return task
    }

    func start(_ id: UUID, engine: String? = nil, model: String? = nil) throws {
        guard !state.stopped else { throw CollectiveFailure.stopped }
        guard let task = state.tasks.first(where: { $0.id == id }), let project = project(task.projectID),
              [.queued, .running].contains(project.status), [.queued, .paused].contains(task.status) else { throw CollectiveFailure.invalid }
        guard task.attempts < 3 else { throw CollectiveFailure.bounds }
        guard !state.tasks.contains(where: { $0.status == .running }) else { throw CollectiveFailure.busy }
        guard task.dependencies.allSatisfy({ id in state.tasks.contains { $0.id == id && $0.status == .completed } }) else {
            throw CollectiveFailure.dependency
        }
        guard let agent = agent(task.agentID), agent.status == .enabled, agent.role == task.role,
              agent.permissions.contains(task.capability), Self.ceiling(agent.role).contains(task.capability) else { throw CollectiveFailure.agent }
        if task.capability == .localInference {
            guard engine == agent.engine, ["local", "opencode"].contains(engine ?? ""), model?.isEmpty == false else { throw CollectiveFailure.invalid }
            guard state.tasks.filter({ $0.projectID == task.projectID }).reduce(0, { $0 + $1.modelCalls }) < 6 else { throw CollectiveFailure.bounds }
        } else if engine != nil || model != nil { throw CollectiveFailure.invalid }
        try update { snapshot in
            Self.editTask(&snapshot, id) {
                $0.status = .running; $0.attempts += 1; $0.startAt = Date(); $0.error = nil
                $0.engine = engine; $0.model = model
                if engine != nil { $0.modelCalls += 1 }
            }
            Self.editProject(&snapshot, task.projectID) { $0.status = .running; $0.reason = nil }
        }
    }

    func complete(_ id: UUID, output: String, artifacts: [CollectiveArtifact] = [], resource: ResearchResources? = nil) throws {
        try Task.checkCancellation()
        guard !state.stopped else { throw CollectiveFailure.stopped }
        guard output.utf8.count <= 32_000, let task = state.tasks.first(where: { $0.id == id && $0.status == .running }),
              let project = project(task.projectID), project.status == .running,
              agent(task.agentID)?.status == .enabled else { throw CollectiveFailure.invalid }
        try update { snapshot in
            Self.editTask(&snapshot, id) {
                Self.settle(&$0); $0.status = .completed; $0.output = output; $0.artifacts = artifacts; $0.resource = resource
            }
            Self.append(&snapshot, project: project, task: id, from: task.agentID, to: "yura",
                        kind: task.role == .verifier ? .verification : .result, content: task.title, attachments: artifacts)
        }
    }

    func rejectCandidate(_ task: CollectiveTask, reason: String, output: String) throws {
        guard let project = project(task.projectID) else { throw CollectiveFailure.invalid }
        try update { snapshot in
            Self.editTask(&snapshot, task.id) {
                Self.settle(&$0)
                $0.status = .queued
                $0.error = reason
            }
            Self.append(&snapshot, project: project, task: task.id, from: task.agentID, to: "yura", kind: .failure,
                        content: reason + "\n\n採用しなかった応答の抜粋\n" + String(output.prefix(1_200)))
        }
    }

    func completeProject(_ id: UUID, summary: String) throws {
        guard !state.stopped, let project = project(id),
              state.tasks.contains(where: { $0.projectID == id }),
              state.tasks.allSatisfy({ $0.projectID != id || $0.status == .completed }) else { throw CollectiveFailure.dependency }
        if project.status == .completed { return }
        try update {
            Self.editProject(&$0, id) { $0.status = .completed; $0.summary = String(summary.prefix(8_000)); $0.reason = nil }
            Self.append(&$0, project: project, task: nil, from: "yura", to: "user", kind: .completion, content: summary)
        }
    }

    func pause(_ id: UUID, reason: String, failed: Bool = false) throws {
        guard let project = project(id), ![.completed, .ended].contains(project.status) else { return }
        try update { snapshot in
            Self.editProject(&snapshot, id) { $0.status = failed ? .failed : .paused; $0.reason = reason }
            for index in snapshot.tasks.indices where snapshot.tasks[index].projectID == id && snapshot.tasks[index].status == .running {
                Self.settle(&snapshot.tasks[index])
                snapshot.tasks[index].status = failed ? .failed : .paused
                snapshot.tasks[index].error = reason
            }
            Self.append(&snapshot, project: project, task: nil, from: "yura", to: "user",
                        kind: failed ? .failure : .status, content: reason)
        }
    }

    func end(_ id: UUID, reason: String) throws {
        guard let project = project(id), ![.completed, .ended].contains(project.status) else { return }
        try update { snapshot in
            Self.editProject(&snapshot, id) { $0.status = .ended; $0.reason = reason }
            for index in snapshot.tasks.indices where snapshot.tasks[index].projectID == id && snapshot.tasks[index].status == .running {
                Self.settle(&snapshot.tasks[index])
                snapshot.tasks[index].status = .ended
                snapshot.tasks[index].error = reason
            }
            Self.append(&snapshot, project: project, task: nil, from: "yura", to: "user", kind: .status, content: reason)
        }
    }

    func resume(_ id: UUID) throws {
        guard !state.stopped, let project = project(id), [.paused, .queued, .failed].contains(project.status) else {
            throw CollectiveFailure.invalid
        }
        try update { snapshot in
            Self.editProject(&snapshot, id) { $0.status = .queued; $0.reason = nil }
            for index in snapshot.tasks.indices where snapshot.tasks[index].projectID == id && snapshot.tasks[index].status == .failed {
                snapshot.tasks[index].status = .queued
            }
            Self.append(&snapshot, project: project, task: nil, from: "user", to: "yura", kind: .status, content: "保存済みの成果から再開します。")
        }
    }

    func stop(_ enabled: Bool) throws {
        try update { $0.stopped = enabled }
        if enabled {
            for project in state.projects where [.running, .queued].contains(project.status) {
                try pause(project.id, reason: "協調の緊急停止")
            }
        }
    }

    func message(projectID: UUID, taskID: UUID?, from: String, to: String, kind: CollectiveMessageKind, content: String,
                 attachments: [CollectiveArtifact] = [], requiresResponse: Bool = false) throws {
        guard let project = project(projectID), !state.stopped else { throw CollectiveFailure.invalid }
        try update { Self.append(&$0, project: project, task: taskID, from: from, to: to, kind: kind,
                                  content: content, attachments: attachments, requiresResponse: requiresResponse) }
    }

    func configure(_ agent: CollectiveAgent, isNew: Bool) throws {
        guard agent.id != "yura", [ "local", "opencode" ].contains(agent.engine), !agent.name.isEmpty,
              agent.name.utf8.count <= 120, agent.instructions.utf8.count <= 2_800, (agent.privateNote?.utf8.count ?? 0) <= 2_000,
              agent.model.utf8.count <= 200,
              (agent.specialty?.utf8.count ?? 0) <= 120, agent.role != .orchestrator,
              Set(agent.permissions).isSubset(of: Self.ceiling(agent.role)) else { throw CollectiveFailure.invalid }
        try update { snapshot in
            if let index = snapshot.agents.firstIndex(where: { $0.id == agent.id }), !isNew, snapshot.agents[index].status != .retired {
                guard !snapshot.tasks.contains(where: { $0.agentID == agent.id && $0.status == .running }) else { throw CollectiveFailure.busy }
                snapshot.agents[index] = agent
            } else {
                guard isNew, snapshot.agents.count < 24 else { throw CollectiveFailure.bounds }
                snapshot.agents.append(agent)
            }
        }
    }

    func setAgentStatus(_ id: String, _ status: CollectiveAgentStatus) throws {
        guard id != "yura", let agent = agent(id), agent.status != .retired else { throw CollectiveFailure.invalid }
        try update { snapshot in
            if let index = snapshot.agents.firstIndex(where: { $0.id == id }) { snapshot.agents[index].status = status }
        }
    }

    func assignedRole(_ role: CollectiveRole, permission: CollectiveCapability) -> Bool {
        state.agents.contains { $0.role == role && $0.status == .enabled && $0.permissions.contains(permission) }
    }

    private static func ceiling(_ role: CollectiveRole) -> Set<CollectiveCapability> {
        Set(CollectiveAgent.builtIns.first(where: { $0.role == role })?.permissions ?? [.localInference])
    }

    private func update(_ body: (inout CollectiveSnapshot) throws -> Void) throws {
        guard available else { throw CollectiveFailure.unavailable }
        var candidate = state
        candidate.notice = nil
        try body(&candidate)
        try save(candidate)
        onChange?()
    }

    private func save(_ candidate: CollectiveSnapshot) throws {
        let data = try JSONEncoder().encode(candidate)
        guard data.count <= 32_000_000 else { throw CollectiveFailure.bounds }
        try data.write(to: folder.appendingPathComponent("journal.json"), options: .atomic)
        state = candidate
    }

    private static func editProject(_ snapshot: inout CollectiveSnapshot, _ id: UUID, _ edit: (inout CollectiveProject) -> Void) {
        if let index = snapshot.projects.firstIndex(where: { $0.id == id }) {
            edit(&snapshot.projects[index])
            snapshot.projects[index].updatedAt = Date()
        }
    }

    private static func editTask(_ snapshot: inout CollectiveSnapshot, _ id: UUID, _ edit: (inout CollectiveTask) -> Void) {
        if let index = snapshot.tasks.firstIndex(where: { $0.id == id }) {
            edit(&snapshot.tasks[index])
            snapshot.tasks[index].updatedAt = Date()
        }
    }

    private static func settle(_ task: inout CollectiveTask) {
        if let start = task.startAt { task.elapsedSeconds += max(0, Date().timeIntervalSince(start)) }
        task.startAt = nil
    }

    private static func append(_ snapshot: inout CollectiveSnapshot, project: CollectiveProject, task: UUID?,
                               from: String, to: String, kind: CollectiveMessageKind, content: String,
                               attachments: [CollectiveArtifact] = [], requiresResponse: Bool = false) {
        snapshot.messages.append(.init(projectID: project.id, taskID: task, researchID: project.researchID,
                                       sender: from, recipient: to, kind: kind, content: String(content.prefix(8_000)),
                                       attachments: attachments, requiresResponse: requiresResponse, approval: "local"))
    }
}
