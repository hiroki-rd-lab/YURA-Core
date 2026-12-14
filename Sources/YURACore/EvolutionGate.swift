import CryptoKit
import Foundation
import LocalAuthentication

enum EvolutionInputOrigin: String, Codable, CaseIterable {
    case localOwnerUI, system, delegated, externalLiterature, webPage, mail, externalMessage, file, toolOutput, agentMessage, memory, generatedCode
}

struct EvolutionOperation: Codable, Equatable {
    enum Kind: String, Codable { case enableSkill, activateCapability, configureAgent, replaceIdentity, deleteMemory }
    let kind: Kind
    let target: String
    let body: String

    fileprivate var fingerprint: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = (try? encoder.encode(self)) ?? Data()
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

struct EvolutionGateReceipt {
    let id: UUID
    let operation: EvolutionOperation
    fileprivate init(id: UUID, operation: EvolutionOperation) { self.id = id; self.operation = operation }
}

/// The same transition is required for the editor, a transfer package and a backup.
/// The imported archive and its notes can be saved without applying its proposed identity.
struct EvolutionIdentityChange: Codable {
    static let target = "59555241-0000-4000-8000-000000000006"
    let previousDigest: String
    let replacement: String
    let transferredCoreActive: Bool

    static func operation(from current: LocalData, to candidate: LocalData) throws -> EvolutionOperation? {
        guard !current.personality.utf8.elementsEqual(candidate.personality.utf8)
                || current.transferredCoreActive != candidate.transferredCoreActive else { return nil }
        try EvolutionInputGuard.check(candidate.personality)
        var prior = Data([current.transferredCoreActive ? 1 : 0])
        prior.append(contentsOf: current.personality.utf8)
        let change = Self(previousDigest: SHA256.hash(data: prior).map { String(format: "%02x", $0) }.joined(),
                          replacement: candidate.personality, transferredCoreActive: candidate.transferredCoreActive)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return .init(kind: .replaceIdentity, target: target, body: String(decoding: try encoder.encode(change), as: UTF8.self))
    }

    static func prepareImport(_ imported: inout LocalData, current: LocalData) throws -> EvolutionOperation? {
        let proposal = try operation(from: current, to: imported)
        imported.personality = current.personality
        imported.transferredCoreActive = current.transferredCoreActive
        imported.preferences = current.preferences
        let existing = Set(current.memories.map(\.id))
        let existingDrafts = Set(current.memoryDrafts.map(\.id))
        for index in imported.memories.indices where !existing.contains(imported.memories[index].id) {
            imported.memories[index].transfer?.externalAllowed = false
        }
        for index in imported.memoryDrafts.indices where !existingDrafts.contains(imported.memoryDrafts[index].id) {
            imported.memoryDrafts[index].transfer?.externalAllowed = false
        }
        return proposal
    }

    static func decode(_ operation: EvolutionOperation) throws -> Self {
        guard operation.kind == .replaceIdentity, operation.target == target else { throw EvolutionGateError.invalid }
        return try JSONDecoder().decode(Self.self, from: Data(operation.body.utf8))
    }

    static func checkWrite(from current: LocalData, to candidate: LocalData, receipt: EvolutionGateReceipt?) throws {
        guard let required = try operation(from: current, to: candidate) else { return }
        guard receipt?.operation.fingerprint == required.fingerprint else { throw EvolutionGateError.changed }
    }
}

struct EvolutionTicket: Codable, Identifiable {
    enum Status: String, Codable { case waiting, used, rejected, expired, changed, applied, applicationFailed }
    let id: UUID
    let operation: EvolutionOperation
    let requestedBy: String
    let purpose: String
    let permissions: [String]
    let createdAt: Date
    let expiresAt: Date
    let fingerprint: String
    var status: Status
    var resolvedAt: Date?
}

enum EvolutionGateError: LocalizedError, Equatable {
    case untrusted, unavailable, invalid, rejected, spent, expired, changed, authentication, stopped, credentials, capacity

    var errorDescription: String? {
        switch self {
        case .untrusted: CoreL10n.text(ja: "信頼できる本人の操作経路を確認できません。", en: "Could not verify a trusted local owner input origin.")
        case .unavailable: CoreL10n.text(ja: "承認履歴を開けないため、この操作を保留しました。", en: "Held because the approval journal is unavailable.")
        case .invalid: CoreL10n.text(ja: "承認する操作または対象を確認できません。", en: "Could not verify the operation or target for approval.")
        case .rejected: CoreL10n.text(ja: "同じ操作はすでに却下されています。", en: "This operation was already rejected.")
        case .spent: CoreL10n.text(ja: "この承認はすでに解決されています。", en: "This approval ticket has already been resolved.")
        case .expired: CoreL10n.text(ja: "承認期限が切れました。", en: "The approval ticket expired.")
        case .changed: CoreL10n.text(ja: "提示した対象または内容が変わりました。改めて承認が必要です。", en: "The target or payload changed and requires re-approval.")
        case .authentication: CoreL10n.text(ja: "macOSでの本人確認を完了できませんでした。", en: "Could not complete macOS owner authentication.")
        case .stopped: CoreL10n.text(ja: "緊急停止中です。", en: "Emergency stop is active.")
        case .credentials: CoreL10n.text(ja: "認証情報に見える内容が含まれています。", en: "Input contains content resembling credentials or secrets.")
        case .capacity: CoreL10n.text(ja: "承認履歴の保存上限に達しました。", en: "Approval journal capacity reached.")
        }
    }
}

/// Detect common explicit credentials in the new write paths. YURA has no interface here for retrieving secrets.
enum EvolutionInputGuard {
    static func checkImport(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        try check(String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    static func check(_ text: String) throws {
        let signatures = [
            #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
            #"\b(?:sk-(?:proj-)?[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9]{12,}|xox[baprs]-[A-Za-z0-9-]{12,}|AKIA[A-Z0-9]{16})\b"#,
            #"(?i)\b(?:authorization\s*:\s*bearer\s+|(?:api[_ -]?key|password|access[_ -]?token|refresh[_ -]?token)\s*[:=]\s*)["']?[A-Za-z0-9._+/=-]{8,}"#
        ]
        guard !signatures.contains(where: { text.range(of: $0, options: .regularExpression) != nil }) else {
            throw EvolutionGateError.credentials
        }
    }
}

@MainActor
final class EvolutionGate {
    struct Journal: Codable {
        var version = 1
        var tickets: [EvolutionTicket] = []
        var stopped = false
    }

    private let folder: URL
    private(set) var state = Journal(stopped: true)
    private(set) var available = false
    private var authenticating: UUID?
    var onChange: (() -> Void)?
    private var path: URL { folder.appendingPathComponent("gate.json") }

    init(folder: URL) { self.folder = folder }

    func load() throws {
        available = false
        state = Journal(stopped: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let root = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard root.isDirectory == true, root.isSymbolicLink != true else { throw EvolutionGateError.unavailable }
        if FileManager.default.fileExists(atPath: path.path) {
            let item = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard item.isRegularFile == true, item.isSymbolicLink != true, (item.fileSize ?? 0) <= 12_000_000 else {
                throw EvolutionGateError.unavailable
            }
            let value = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: path))
            guard value.version == 1 else { throw EvolutionGateError.unavailable }
            state = value
        } else {
            // On an existing installation a missing journal must not clear a stop or a denial.
            guard !FileManager.default.fileExists(atPath: folder.appendingPathComponent("Task Ledger/research.json").path) else {
                throw EvolutionGateError.unavailable
            }
            try save(Journal())
        }
        available = true
    }

    func presentation(now: Date = Date()) -> Journal {
        var value = state
        let waiting = value.tickets.filter { $0.status == .waiting && $0.expiresAt > now }
        let past = value.tickets.filter { $0.status != .waiting || $0.expiresAt <= now }.suffix(30).map { ticket in
            guard ticket.status == .waiting else { return ticket }
            var expired = ticket
            expired.status = .expired
            return expired
        }
        value.tickets = Array(past) + waiting
        return value
    }

    func ticket(_ id: UUID) -> EvolutionTicket? { state.tickets.first { $0.id == id } }

    private func wasRejected(_ operation: EvolutionOperation) -> Bool {
        let fingerprint = operation.fingerprint
        let identity = try? EvolutionIdentityChange.decode(operation)
        return state.tickets.contains { item in
            guard item.status == .rejected else { return false }
            if item.fingerprint == fingerprint { return true }
            guard let identity, let previous = try? EvolutionIdentityChange.decode(item.operation) else { return false }
            return identity.replacement == previous.replacement
        }
    }

    @discardableResult
    func request(_ operation: EvolutionOperation, requestedBy: String, purpose: String, permissions: [String],
                 now: Date = Date()) throws -> UUID {
        guard available else { throw EvolutionGateError.unavailable }
        guard !state.stopped else { throw EvolutionGateError.stopped }
        guard UUID(uuidString: operation.target) != nil || operation.kind == .configureAgent,
              (1...140).contains(operation.target.utf8.count), (1...12_000).contains(operation.body.utf8.count),
              (1...140).contains(requestedBy.utf8.count), purpose.utf8.count <= 800,
              permissions.count <= 12, permissions.allSatisfy({ $0.utf8.count <= 120 }) else { throw EvolutionGateError.invalid }
        try EvolutionInputGuard.check(operation.body)
        try EvolutionInputGuard.check(requestedBy)
        try EvolutionInputGuard.check(purpose)
        try EvolutionInputGuard.check(operation.target)
        for permission in permissions { try EvolutionInputGuard.check(permission) }
        let fingerprint = operation.fingerprint
        if wasRejected(operation) { throw EvolutionGateError.rejected }
        if let existing = state.tickets.first(where: { $0.fingerprint == fingerprint && $0.expiresAt > now && $0.status == .waiting }) {
            return existing.id
        }
        guard state.tickets.count < 600, state.tickets.filter({ $0.status == .waiting && $0.expiresAt > now }).count < 12 else {
            throw EvolutionGateError.capacity
        }
        let ticket = EvolutionTicket(id: UUID(), operation: operation, requestedBy: requestedBy, purpose: purpose, permissions: permissions,
                                     createdAt: now, expiresAt: now.addingTimeInterval(900), fingerprint: fingerprint, status: .waiting)
        var revised = state
        revised.tickets.append(ticket)
        try save(revised)
        return ticket.id
    }

    func claim(_ id: UUID, exact operation: EvolutionOperation, origin: EvolutionInputOrigin) async throws -> EvolutionGateReceipt {
        try validate(id, exact: operation, origin: origin, now: Date())
        guard authenticating == nil else { throw EvolutionGateError.authentication }
        authenticating = id
        defer { authenticating = nil }
        let context = LAContext()
        var detail: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &detail) else { throw EvolutionGateError.authentication }
        let approved = (try? await context.evaluatePolicy(.deviceOwnerAuthentication,
            localizedReason: "YURAに表示されている変更を今回だけ承認する")) ?? false
        guard approved else { throw EvolutionGateError.authentication }
        try Task.checkCancellation()
        return try consume(id, exact: operation, origin: origin, now: Date())
    }

    func reject(_ id: UUID, origin: EvolutionInputOrigin) throws {
        guard origin == .localOwnerUI else { throw EvolutionGateError.untrusted }
        guard let request = ticket(id), request.status == .waiting else { throw EvolutionGateError.spent }
        try resolve(id, status: .rejected)
    }

    func expireWaiting(now: Date = Date()) throws {
        guard available else { return }
        let expired = state.tickets.indices.filter { state.tickets[$0].status == .waiting && state.tickets[$0].expiresAt <= now }
        guard !expired.isEmpty else { return }
        var revised = state
        for index in expired {
            revised.tickets[index].status = .expired
            revised.tickets[index].resolvedAt = now
        }
        try save(revised)
    }

    func result(_ receipt: EvolutionGateReceipt, applied: Bool) throws {
        guard ticket(receipt.id)?.status == .used else { throw EvolutionGateError.spent }
        try resolve(receipt.id, status: applied ? .applied : .applicationFailed)
    }

    func setStopped(_ value: Bool) throws {
        guard available else { throw EvolutionGateError.unavailable }
        var revised = state
        revised.stopped = value
        if value {
            let now = Date()
            for index in revised.tickets.indices where revised.tickets[index].status == .waiting {
                revised.tickets[index].status = .expired
                revised.tickets[index].resolvedAt = now
            }
        }
        do { try save(revised) }
        catch {
            if value {
                state = revised
                onChange?()
            }
            throw error
        }
    }

    private func validate(_ id: UUID, exact operation: EvolutionOperation, origin: EvolutionInputOrigin, now: Date) throws {
        guard origin == .localOwnerUI else { throw EvolutionGateError.untrusted }
        guard available else { throw EvolutionGateError.unavailable }
        guard !state.stopped else { throw EvolutionGateError.stopped }
        guard let request = ticket(id) else { throw EvolutionGateError.invalid }
        if request.status == .rejected { throw EvolutionGateError.rejected }
        guard request.status == .waiting else { throw EvolutionGateError.spent }
        guard now >= request.createdAt, now < request.expiresAt else { throw EvolutionGateError.expired }
        guard operation.fingerprint == request.fingerprint else { throw EvolutionGateError.changed }
        guard !wasRejected(operation) else { throw EvolutionGateError.rejected }
    }

    private func consume(_ id: UUID, exact operation: EvolutionOperation, origin: EvolutionInputOrigin,
                         now: Date) throws -> EvolutionGateReceipt {
        try validate(id, exact: operation, origin: origin, now: now)
        try resolve(id, status: .used)
        return .init(id: id, operation: operation)
    }

    private func resolve(_ id: UUID, status: EvolutionTicket.Status) throws {
        guard available, let offset = state.tickets.firstIndex(where: { $0.id == id }) else { throw EvolutionGateError.invalid }
        var revised = state
        revised.tickets[offset].status = status
        revised.tickets[offset].resolvedAt = Date()
        try save(revised)
    }

    private func save(_ revised: Journal) throws {
        let bytes = try JSONEncoder().encode(revised)
        guard bytes.count <= 12_000_000 else { throw EvolutionGateError.capacity }
        try bytes.write(to: path, options: .atomic)
        state = revised
        onChange?()
    }
}

#if YURA_EVOLUTION_SMOKE
extension EvolutionGate {
    // Test-only consumption after a fixture attests owner presence. It cannot ship in YURA.app.
    func claimFixture(_ id: UUID, exact operation: EvolutionOperation, origin: EvolutionInputOrigin, now: Date = Date()) throws -> EvolutionGateReceipt {
        try consume(id, exact: operation, origin: origin, now: now)
    }
}
#endif
