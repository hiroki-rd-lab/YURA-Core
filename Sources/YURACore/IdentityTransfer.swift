import Foundation
import CryptoKit

enum TransferKind: String, Codable { case note, extended, example }
enum TransferEvidence: String, Codable {
    case userStatement, analysis, documentedSummary, normative, example
}

struct TransferMetadata: Codable, Equatable {
    var title: String
    var kind: TransferKind
    var documentDate: String
    var occurredAt: String?
    var importance: Double
    var tags: [String]
    var evidence: TransferEvidence
    var externalAllowed: Bool
    var editedFromSource: Bool? = nil
}

struct IdentityArchive: Codable, Equatable {
    var digest: String
    var title: String
    var documentDate: String
    var sourceMarkdown: String
}

struct IdentityTransfer: Codable {
    struct Entry: Codable, Identifiable {
        var id: UUID
        var kind: TransferKind
        var category: MemoryCategory
        var title: String
        var text: String
        var source: String
        var documentDate: String
        var occurredAt: String?
        var confidence: Double?
        var importance: Double
        var tags: [String]
        var evidence: TransferEvidence
        var externalAllowed: Bool

        var metadata: TransferMetadata {
            .init(title: title, kind: kind, documentDate: documentDate, occurredAt: occurredAt,
                  importance: importance, tags: tags, evidence: evidence, externalAllowed: externalAllowed)
        }

        func note(id: UUID, text: String) -> MemoryNote {
            MemoryNote(id: id, text: text, category: category, source: source,
                       confidence: confidence, transfer: metadata)
        }
    }

    enum Collision: String, Encodable {
        case new, duplicate, conflict
    }

    var kind: String
    var version: Int
    var title: String
    var documentDate: String
    var sourceMarkdown: String
    var core: String
    var entries: [Entry]

    static let format = "yura.identity-transfer"

    func validate() throws {
        guard kind == Self.format, version == 1,
              !title.isEmpty, title.utf16.count <= 300, Self.isDate(documentDate),
              !sourceMarkdown.isEmpty, sourceMarkdown.utf8.count <= 1_000_000,
              !core.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, core.utf16.count <= 2_000,
              entries.count <= LocalDataStore.memoryLimit,
              Set(entries.map(\.id)).count == entries.count else { throw TransferError.invalidPackage }
        for entry in entries {
            guard entry.category != .working,
                  !entry.title.isEmpty, entry.title.utf16.count <= 300,
                  !entry.source.isEmpty, Self.isDate(entry.documentDate),
                  entry.occurredAt.map(Self.isDate) ?? true,
                  entry.importance.isFinite, (0...1).contains(entry.importance),
                  entry.tags.count <= 32, entry.tags.allSatisfy({ !$0.isEmpty && $0.utf16.count <= 100 }),
                  entry.kind == .note || entry.category == .identity,
                  (entry.kind == .example) == (entry.evidence == .example),
                  entry.note(id: entry.id, text: entry.text).isValid else { throw TransferError.invalidPackage }
        }
    }

    func collision(for entry: Entry, text: String, in notes: [MemoryNote]) -> (Collision, MemoryNote?) {
        let candidates = notes.filter { $0.category == entry.category && ($0.transfer?.kind ?? .note) == entry.kind }
        if let exact = candidates.first(where: { $0.text == text }) { return (.duplicate, exact) }
        if let conflicting = notes.first(where: { $0.id == entry.id }) ??
            candidates.first(where: { $0.transfer?.title == entry.title }) {
            return (.conflict, conflicting)
        }
        return (.new, nil)
    }

    @discardableResult
    func apply(to data: inout LocalData, core approvedCore: String?, selection: [UUID: String]) throws -> Int {
        try validate()
        guard Set(selection.keys).isSubset(of: Set(entries.map(\.id))) else { throw TransferError.invalidSelection }
        var candidate = data
        if let approvedCore {
            guard !approvedCore.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  approvedCore.utf16.count <= 2_000 else { throw TransferError.invalidSelection }
            candidate.personality = approvedCore
            candidate.transferredCoreActive = true
        }
        var added = 0
        for entry in entries {
            guard let text = selection[entry.id]?.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
            let (status, _) = collision(for: entry, text: text, in: candidate.memories)
            if status == .duplicate { continue }
            let id = candidate.memories.contains { $0.id == entry.id } ? UUID() : entry.id
            var note = entry.note(id: id, text: text)
            note.transfer?.externalAllowed = false
            if text != entry.text.trimmingCharacters(in: .whitespacesAndNewlines) {
                note.transfer?.editedFromSource = true
            }
            guard note.isValid else { throw TransferError.invalidSelection }
            candidate.memories.append(note)
            added += 1
        }
        guard candidate.memories.count <= LocalDataStore.memoryLimit else { throw TransferError.invalidSelection }
        if added > 0 || approvedCore != nil {
            let hash = SHA256.hash(data: Data(sourceMarkdown.utf8)).map { String(format: "%02x", $0) }.joined()
            if !candidate.identityArchives.contains(where: { $0.digest == hash }) {
                candidate.identityArchives.append(.init(digest: hash, title: title, documentDate: documentDate, sourceMarkdown: sourceMarkdown))
            }
        }
        data = candidate
        return added
    }

    private static func isDate(_ date: String) -> Bool {
        date.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil &&
            (try? Date(date, strategy: .iso8601.year().month().day().dateSeparator(.dash))) != nil
    }

    enum TransferError: LocalizedError {
        case invalidPackage, invalidSelection

        var errorDescription: String? {
            switch self {
            case .invalidPackage: CoreL10n.text(ja: "人格・記憶資料の形式を確認できません。", en: "Could not verify the persona/memory package format.")
            case .invalidSelection: CoreL10n.text(ja: "選択した人格や記憶の内容を確認してください。", en: "Check the selected persona and memory entries.")
            }
        }
    }
}
