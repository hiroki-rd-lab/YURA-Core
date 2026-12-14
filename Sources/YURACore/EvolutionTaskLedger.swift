import CryptoKit
import Foundation

enum EvolutionTaskSource: String, Codable, Sendable { case conversation, action, research, collective, evolution }

enum EvolutionTaskStatus: String, Codable, Sendable {
    case queued, running, waitingForUser, awaitingApproval, waitingForResponse, waitingForResources
    case interrupted, verifying, revising, onHold, failed, completed, cancelled

    var needsRecovery: Bool { [.running, .verifying, .revising, .waitingForResponse].contains(self) }
    var closed: Bool { self == .completed || self == .cancelled }
}

enum EvolutionTaskApproval: String, Codable, Sendable { case notRequired, awaiting, recorded, unknown }

enum EvolutionEvidenceKind: String, Codable, Sendable {
    case verifiedFile, toolReceipt, deliveredMessage, executionCheckpoint, verificationRecord, retrievedSources
}

struct EvolutionTaskEvidence: Codable, Sendable {
    let kind: EvolutionEvidenceKind
    let reference: String
    let summary: String
    var sha256: String? = nil
    var checkedAt: Date? = nil
}

struct EvolutionTaskUpdate: Codable, Sendable {
    let status: EvolutionTaskStatus
    let date: Date
    let note: String
}

struct EvolutionTaskRow: Codable, Identifiable, Sendable {
    var id = UUID()
    var parentID: UUID? = nil
    var researchID: UUID? = nil
    let source: EvolutionTaskSource
    let summary: String
    let request: String
    let requester: String
    let assignee: String
    var status: EvolutionTaskStatus = .queued
    var createdAt = Date()
    var updatedAt = Date()
    var dueAt: Date? = nil
    var priority: Int? = nil
    var next: String? = nil
    var dependencies: [UUID] = []
    var approval: EvolutionTaskApproval = .notRequired
    var approvalID: UUID? = nil
    var model: String? = nil
    var evidence: [EvolutionTaskEvidence] = []
    var issue: String? = nil
    var modelCalls: Int? = nil
    var attempts: Int? = nil
    var durationSeconds: Double? = nil
    var methodFingerprint: String? = nil
    var comparisonIssue: String? = nil
    var history: [EvolutionTaskUpdate] = []
}

enum EvolutionLedgerError: LocalizedError, Equatable {
    case unavailable, invalid, duplicateKey, evidence, wrongState, missingDependency, capacity

    var errorDescription: String? {
        switch self {
        case .unavailable: "作業台帳を開けません。"
        case .invalid: "作業台帳の入力を確認できません。"
        case .duplicateKey: "同じ依頼キーが異なる内容に使われています。"
        case .evidence: "成果物の実在、内容、または照合記録を確認できません。"
        case .wrongState: "作業の現在の状態からこの操作はできません。"
        case .missingDependency: "先行する作業の完了証拠を確認できません。"
        case .capacity: "作業台帳の保存上限に達しています。"
        }
    }
}

struct EvolutionTaskLedgerState: Codable {
    var version = 1
    var rows: [EvolutionTaskRow] = []
    fileprivate var requests: [String: UUID] = [:]
}

/// Evolution checkpoints are authoritative here. Existing activity owners retain their own journals.
@MainActor
final class EvolutionTaskLedger {
    private let index: WorkspaceTools
    let outputs: WorkspaceTools
    private var previousHash: String?
    private(set) var state = EvolutionTaskLedgerState()
    private(set) var available = false

    init(folder: URL) {
        index = WorkspaceTools(root: folder.appendingPathComponent("Task Ledger", isDirectory: true))
        outputs = WorkspaceTools(root: folder.appendingPathComponent("Task Evidence", isDirectory: true))
    }

    func load() throws {
        available = false
        try index.prepare()
        try outputs.prepare()
        do {
            // WorkspaceTools uses a hash-checked atomic replacement for its JSON index.
            let document = try index.readResearchArtifact(path: "research.json", maxBytes: WorkspaceTools.maximumResearchIndexBytes)
            let saved = try JSONDecoder().decode(EvolutionTaskLedgerState.self, from: Data(document.text.utf8))
            guard saved.version == 1, Set(saved.rows.map(\.id)).count == saved.rows.count else { throw EvolutionLedgerError.invalid }
            state = saved
            previousHash = document.sha256
        } catch WorkspaceError.notFound {
            state = .init()
            previousHash = nil
        }
        var recovered = state
        let recoverable = recovered.rows.indices.filter { recovered.rows[$0].status.needsRecovery }
        for position in recoverable {
            Self.record(&recovered.rows[position], status: .interrupted, next: "台帳の保存済みの工程を確認して再開する",
                        issue: "前回の実行が途中で終わりました。自動では再実行しません。")
        }
        if !recoverable.isEmpty { try persist(recovered) }
        available = true
    }

    @discardableResult
    func begin(summary: String, request: String, requester: String, assignee: String, requestKey: String,
               parentID: UUID? = nil, researchID: UUID? = nil, dependencies: [UUID] = [], dueAt: Date? = nil,
               priority: Int? = nil) throws -> UUID {
        guard available else { throw EvolutionLedgerError.unavailable }
        guard Self.valid(summary, 600), Self.valid(request, 12_000), Self.valid(requester, 120), Self.valid(assignee, 120),
              Self.valid(requestKey, 400), dependencies.count <= 12, Set(dependencies).count == dependencies.count,
              priority.map({ (0...4).contains($0) }) ?? true else { throw EvolutionLedgerError.invalid }
        if let existing = state.requests[requestKey] {
            guard let row = state.rows.first(where: { $0.id == existing }),
                  row.summary == summary, row.request == request, row.requester == requester, row.assignee == assignee,
                  row.parentID == parentID, row.researchID == researchID, row.dependencies == dependencies,
                  row.dueAt == dueAt, row.priority == priority else { throw EvolutionLedgerError.duplicateKey }
            return row.id
        }
        guard state.rows.count < 1_024 else { throw EvolutionLedgerError.capacity }
        guard dependencies.allSatisfy({ id in state.rows.contains { $0.id == id } }) else { throw EvolutionLedgerError.missingDependency }
        var next = state
        var row = EvolutionTaskRow(parentID: parentID, researchID: researchID, source: .evolution, summary: summary,
                                   request: request, requester: requester, assignee: assignee, dueAt: dueAt,
                                   priority: priority, dependencies: dependencies)
        row.history.append(.init(status: .queued, date: row.createdAt, note: "実行前に依頼を登録"))
        next.rows.append(row)
        next.requests[requestKey] = row.id
        try persist(next)
        return row.id
    }

    func transition(_ id: UUID, status: EvolutionTaskStatus, next: String? = nil, issue: String? = nil,
                    approval: EvolutionTaskApproval? = nil, approvalID: UUID? = nil) throws {
        guard let row = state.rows.first(where: { $0.id == id }),
              !row.status.closed, status != .completed else { throw EvolutionLedgerError.wrongState }
        if status == .running {
            guard row.dependencies.allSatisfy({ dependency in state.rows.contains { $0.id == dependency && $0.status == .completed } }) else {
                throw EvolutionLedgerError.missingDependency
            }
            // The displayed approval is a reference to a gate record. The caller must still consume the actual permit.
            if row.status == .awaitingApproval && (approval != .recorded || approvalID == nil || approvalID != row.approvalID) {
                throw EvolutionLedgerError.wrongState
            }
        }
        if status == .awaitingApproval, approvalID == nil { throw EvolutionLedgerError.invalid }
        try replace(id) { row in
            if let approval { row.approval = approval }
            if status == .awaitingApproval { row.approval = .awaiting }
            if let approvalID { row.approvalID = approvalID }
            Self.record(&row, status: status, next: next, issue: issue)
        }
    }

    func completeReport(_ id: UUID, text: String) throws {
        let path = Self.path(for: id)
        try ensureCompletable(id)
        guard Self.valid(text, 256 * 1_024) else { throw EvolutionLedgerError.evidence }
        let artifact: WorkspaceArtifact
        do {
            artifact = try outputs.create(path: path, text: text)
        } catch WorkspaceError.exists {
            let document = try outputs.read(path: path)
            guard document.text == text else { throw EvolutionLedgerError.evidence }
            artifact = .init(path: document.path, bytes: document.bytes, sha256: document.sha256)
        }
        try completeDocument(id, artifact: artifact)
    }

    func completeDocument(_ id: UUID, artifact: WorkspaceArtifact) throws {
        try ensureCompletable(id)
        guard artifact.path == Self.path(for: id),
              let document = try? outputs.read(path: artifact.path),
              document.sha256 == artifact.sha256, document.bytes == artifact.bytes,
              Self.valid(document.text, 256 * 1_024) else { throw EvolutionLedgerError.evidence }
        try replace(id) { row in
            row.evidence = [.init(kind: .verifiedFile, reference: document.path, summary: "台帳の専用領域で読み戻した資料",
                                  sha256: document.sha256, checkedAt: Date())]
            Self.record(&row, status: .completed, next: nil, issue: nil)
        }
    }

    func reviewInputs(_ rows: [EvolutionTaskRow]) -> [EvolutionTaskRow] {
        let bookkeeping = Set(state.requests.compactMap { key, id in
            key.hasPrefix("scheduled-review/") || key.hasPrefix("manual-review/") ? id : nil
        })
        return rows.filter { !bookkeeping.contains($0.id) || ![.running, .completed].contains($0.status) }
    }

    func projection(tasks: [YuraTask], actionJobs: [ActionJob], research: ResearchLabState, collective: CollectiveSnapshot,
                    archive: ResearchArchive, workspace: WorkspaceTools, verifyArtifacts: Bool = true,
                    conversationApproval: UUID? = nil) -> [EvolutionTaskRow] {
        let rows = state.rows.map { original -> EvolutionTaskRow in
            guard original.status == .completed, verifyArtifacts else { return original }
            var row = original
            if let evidence = row.evidence.first, evidence.kind == .verifiedFile,
               evidence.reference == Self.path(for: row.id),
               let document = try? outputs.read(path: evidence.reference), document.sha256 == evidence.sha256 { return row }
            row.status = .verifying
            row.issue = "完了時の保存資料を現在のファイルと照合できません。"
            row.evidence = []
            return row
        }
        return EvolutionLedgerProjection.rows(own: rows, tasks: tasks, actionJobs: actionJobs, research: research,
                                              collective: collective, archive: archive, workspace: workspace,
                                              verifyArtifacts: verifyArtifacts, conversationApproval: conversationApproval)
    }

    private func ensureCompletable(_ id: UUID) throws {
        guard available else { throw EvolutionLedgerError.unavailable }
        guard let row = state.rows.first(where: { $0.id == id }), [.running, .verifying, .revising].contains(row.status),
              row.approval != .awaiting else { throw EvolutionLedgerError.wrongState }
        guard row.dependencies.allSatisfy({ dependency in state.rows.contains { $0.id == dependency && $0.status == .completed } }) else {
            throw EvolutionLedgerError.missingDependency
        }
    }

    private func replace(_ id: UUID, _ change: (inout EvolutionTaskRow) -> Void) throws {
        guard available else { throw EvolutionLedgerError.unavailable }
        guard let position = state.rows.firstIndex(where: { $0.id == id }) else { throw EvolutionLedgerError.invalid }
        var candidate = state
        change(&candidate.rows[position])
        try persist(candidate)
    }

    private func persist(_ candidate: EvolutionTaskLedgerState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(candidate)
        guard bytes.count <= WorkspaceTools.maximumResearchIndexBytes else { throw EvolutionLedgerError.capacity }
        try index.saveResearchIndex(String(decoding: bytes, as: UTF8.self), previousSHA256: previousHash)
        previousHash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        state = candidate
    }

    private static func path(for id: UUID) -> String { id.uuidString.lowercased() + ".md" }

    private static func valid(_ text: String, _ limit: Int) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= limit && !text.utf8.contains(0)
    }

    private static func record(_ row: inout EvolutionTaskRow, status: EvolutionTaskStatus, next: String?, issue: String?) {
        let now = Date()
        row.status = status
        row.next = next.map { String($0.prefix(1_000)) }
        row.issue = issue.map { String($0.prefix(1_000)) }
        row.updatedAt = now
        row.history.append(.init(status: status, date: now, note: row.issue ?? row.next ?? "状態を保存"))
        row.history = Array(row.history.suffix(32))
    }
}
