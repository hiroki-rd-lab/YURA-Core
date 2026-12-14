import Foundation

func localTimestamp() -> Int64 {
    Int64(Date().timeIntervalSince1970 * 1000)
}

enum MemoryCategory: String, Codable, CaseIterable, Sendable {
    case identity
    case profile
    case semantic
    case episodic
    case project
    case procedural
    case working
}

struct MemoryNote: Codable, Equatable, Identifiable {
    var id: UUID
    var text: String
    var category: MemoryCategory
    var source: String
    var createdAt: Int64
    var updatedAt: Int64
    var confidence: Double?
    var transfer: TransferMetadata?
    var relationships: [MemoryRelationship]?
    var groundingExcerpt: String?

    init(
        id: UUID = UUID(),
        text: String,
        category: MemoryCategory = .semantic,
        source: String = "manual",
        createdAt: Int64 = localTimestamp(),
        updatedAt: Int64 = localTimestamp(),
        confidence: Double? = nil,
        transfer: TransferMetadata? = nil,
        relationships: [MemoryRelationship]? = nil,
        groundingExcerpt: String? = nil
    ) {
        self.id = id
        self.text = text
        self.category = category
        self.source = source
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.confidence = confidence
        self.transfer = transfer
        self.relationships = relationships
        self.groundingExcerpt = groundingExcerpt
    }

    var isValid: Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, text.utf16.count <= 4_000 else { return false }
        guard source.utf16.count <= 600 else { return false }
        if let confidence, !(confidence.isFinite && (0...1).contains(confidence)) { return false }
        if let relationships, !(relationships.count <= 12 && relationships.allSatisfy(\.isValid)) { return false }
        if let groundingExcerpt {
            let trimmedExcerpt = groundingExcerpt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedExcerpt.isEmpty, groundingExcerpt.utf16.count <= 2_000 else { return false }
        }
        return true
    }
}

enum TaskStatus: String, Codable, Equatable {
    case queued
    case running
    case completed
    case failed
    case cancelled
    case interrupted

    var isPending: Bool {
        self == .queued || self == .running
    }
}

struct YuraTask: Codable, Equatable, Identifiable {
    var id: UUID
    var prompt: String
    var response: String
    var status: TaskStatus
    var activity: String
    var includeMemory: Bool
    var engine: EngineID
    var model: String
    var kind: RequestKind
    var createdAt: Int64
    var verifiedFacts: [String]?
    var localTransferHistory: Bool?
    var memorySources: [MemorySource]?
    var invalidCitationCount: Int?
    var sentMemoryIds: [UUID]?
    var reflection: ReflectionReport?

    init(
        id: UUID = UUID(),
        prompt: String,
        response: String = "",
        status: TaskStatus = .queued,
        activity: String = "",
        includeMemory: Bool = false,
        engine: EngineID,
        model: String,
        kind: RequestKind = .chat,
        createdAt: Int64 = localTimestamp(),
        verifiedFacts: [String]? = nil,
        localTransferHistory: Bool? = nil,
        memorySources: [MemorySource]? = nil,
        invalidCitationCount: Int? = nil,
        sentMemoryIds: [UUID]? = nil,
        reflection: ReflectionReport? = nil
    ) {
        self.id = id
        self.prompt = prompt
        self.response = response
        self.status = status
        self.activity = activity
        self.includeMemory = includeMemory
        self.engine = engine
        self.model = model
        self.kind = kind
        self.createdAt = createdAt
        self.verifiedFacts = verifiedFacts
        self.localTransferHistory = localTransferHistory
        self.memorySources = memorySources
        self.invalidCitationCount = invalidCitationCount
        self.sentMemoryIds = sentMemoryIds
        self.reflection = reflection
    }
}

struct LocalData: Codable, Equatable {
    static let version = 6
    static let defaultPersonality = CoreConfig().defaultPersonality

    var version: Int = LocalData.version
    var personality: String = LocalData.defaultPersonality
    var transferredCoreActive: Bool = false
    var preferences: EnginePreferences = EnginePreferences()
    var memories: [MemoryNote] = []
    var memoryDrafts: [MemoryNote] = []
    var tasks: [YuraTask] = []
    var identityArchives: [IdentityArchive] = []

    var hasIdentityTransfer: Bool {
        transferredCoreActive || !identityArchives.isEmpty || memories.contains { $0.transfer != nil }
    }

    mutating func interruptPendingTasks() {
        for index in tasks.indices where tasks[index].status.isPending {
            tasks[index].status = .interrupted
            if tasks[index].activity.isEmpty {
                tasks[index].activity = "Interrupted before completion."
            }
        }
    }

    mutating func mergeNotes(_ incoming: [MemoryNote]) {
        var existingIDs = Set(memories.map(\.id))
        var existingTexts = Set(memories.map {
            $0.text.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        })
        for var note in incoming where note.isValid {
            guard memories.count < LocalDataStore.memoryLimit else { break }
            let normalized = note.text.precomposedStringWithCompatibilityMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !existingTexts.contains(normalized) else { continue }
            if existingIDs.contains(note.id) {
                note.id = UUID()
            }
            note.transfer?.externalAllowed = false
            memories.append(note)
            existingIDs.insert(note.id)
            existingTexts.insert(normalized)
        }
    }
}

enum ImportedData {
    case identityTransfer(IdentityTransfer)
    case backup(LocalData)
    case notes([MemoryNote])
}

final class LocalDataStore {
    static let memoryLimit = 1_000
    private static let maxImportBytes = 16 * 1024 * 1024

    enum DataError: LocalizedError, Equatable {
        case invalidData
        case invalidNotes
        case symlinkBlocked
        case personalDirectoryBlocked
        case fileTooLarge

        var errorDescription: String? {
            switch self {
            case .invalidData: CoreL10n.text(ja: "ローカルデータの形式が無効です。", en: "The local data file format is invalid.")
            case .invalidNotes: CoreL10n.text(ja: "記憶ノートの形式または検証条件を満たしていません。", en: "One or more memory notes failed validation.")
            case .symlinkBlocked: CoreL10n.text(ja: "シンボリックリンク経由の読み書きは禁止されています。", en: "Refusing to read or write through a symbolic link.")
            case .personalDirectoryBlocked: CoreL10n.text(ja: "YURA Personalのデータフォルダにはアクセスできません。", en: "Refusing to access the YURA Personal data directory.")
            case .fileTooLarge: CoreL10n.text(ja: "選択したファイルがサイズ上限を超えています。", en: "The selected file exceeds the maximum allowed size.")
            }
        }
    }

    let folder: URL
    private let fileManager: FileManager

    init(folder: URL, fileManager: FileManager = .default) {
        self.folder = folder
        self.fileManager = fileManager
    }

    var dataURL: URL {
        folder.appendingPathComponent("yura-core.json")
    }

    var taskWorkspace: URL {
        folder.appendingPathComponent("Task Workspace", isDirectory: true)
    }

    func prepare() throws {
        try assertSafeFolder(folder)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        try assertNotSymlink(folder)
        try fileManager.createDirectory(at: taskWorkspace, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        try assertNotSymlink(taskWorkspace)
    }

    func read(from url: URL) throws -> LocalData {
        try assertSafeFile(url, maxBytes: Self.maxImportBytes)
        let bytes = try Data(contentsOf: url)
        do {
            return try JSONDecoder().decode(LocalData.self, from: bytes)
        } catch {
            throw DataError.invalidData
        }
    }

    func write(_ data: LocalData, to url: URL) throws {
        try assertSafeFolder(url.deletingLastPathComponent())
        if fileManager.fileExists(atPath: url.path) {
            try assertNotSymlink(url)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(data)
        try bytes.write(to: url, options: .atomic)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func readMemoryReview(from url: URL) throws -> MemoryReviewFile {
        try assertSafeFile(url, maxBytes: Self.maxImportBytes)
        let bytes = try Data(contentsOf: url)
        do {
            return try JSONDecoder().decode(MemoryReviewFile.self, from: bytes)
        } catch {
            throw DataError.invalidNotes
        }
    }

    func readImport(from url: URL) throws -> ImportedData {
        try assertSafeFile(url, maxBytes: Self.maxImportBytes)
        let bytes = try Data(contentsOf: url)
        let decoder = JSONDecoder()

        if let transfer = try? decoder.decode(IdentityTransfer.self, from: bytes),
           transfer.kind == IdentityTransfer.format || transfer.kind == "yura-core.identity-transfer" {
            try transfer.validate()
            return .identityTransfer(transfer)
        }

        if let backup = try? decoder.decode(LocalData.self, from: bytes),
           backup.memories.allSatisfy(\.isValid), backup.memoryDrafts.allSatisfy(\.isValid) {
            return .backup(backup)
        }

        if let wrapped = try? decoder.decode(NotesEnvelope.self, from: bytes) {
            let notes = try wrapped.notes.map { try $0.toMemoryNote() }
            guard !notes.isEmpty else { throw DataError.invalidNotes }
            return .notes(notes)
        }

        if let items = try? decoder.decode([ImportedNoteItem].self, from: bytes) {
            let notes = try items.map { try $0.toMemoryNote() }
            guard !notes.isEmpty else { throw DataError.invalidNotes }
            return .notes(notes)
        }

        if let text = String(data: bytes, encoding: .utf8),
           url.pathExtension.lowercased() == "md" || url.pathExtension.lowercased() == "txt" {
            let notes = parseMarkdownNotes(text, source: url.lastPathComponent)
            guard !notes.isEmpty else { throw DataError.invalidNotes }
            return .notes(notes)
        }

        throw DataError.invalidData
    }

    private func assertSafeFolder(_ directory: URL) throws {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let personal = support.appendingPathComponent("YURA", isDirectory: true).standardizedFileURL.path
        let candidate = directory.standardizedFileURL.path
        if candidate == personal || candidate.hasPrefix(personal + "/") {
            throw DataError.personalDirectoryBlocked
        }
        if fileManager.fileExists(atPath: directory.path) {
            try assertNotSymlink(directory)
        }
    }

    private func assertSafeFile(_ url: URL, maxBytes: Int) throws {
        try assertSafeFolder(url.deletingLastPathComponent())
        try assertNotSymlink(url)
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else { throw DataError.invalidData }
        if let size = values.fileSize, size > maxBytes {
            throw DataError.fileTooLarge
        }
    }

    private func assertNotSymlink(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
        if values.isSymbolicLink == true {
            throw DataError.symlinkBlocked
        }
    }

    private func parseMarkdownNotes(_ markdown: String, source: String) -> [MemoryNote] {
        let now = localTimestamp()
        var sections: [(heading: String, lines: [String])] = []
        var currentHeading = ""
        var currentLines: [String] = []

        for line in markdown.components(separatedBy: .newlines) {
            if line.hasPrefix("#") {
                if !currentLines.isEmpty {
                    sections.append((currentHeading, currentLines))
                }
                currentHeading = line.drop(while: { $0 == "#" || $0 == " " }).trimmingCharacters(in: .whitespaces)
                currentLines = []
            } else {
                currentLines.append(line)
            }
        }
        if !currentLines.isEmpty {
            sections.append((currentHeading, currentLines))
        }

        return sections.compactMap { section in
            let body = section.lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            let combined = section.heading.isEmpty ? body : "\(section.heading)\n\(body)"
            let note = MemoryNote(
                text: String(combined.prefix(4_000)),
                category: .semantic,
                source: String(source.prefix(600)),
                createdAt: now,
                updatedAt: now
            )
            return note.isValid ? note : nil
        }
    }

    private struct NotesEnvelope: Decodable {
        var notes: [ImportedNoteItem]
    }

    private struct ImportedNoteItem: Decodable {
        var id: UUID?
        var text: String
        var category: MemoryCategory?
        var source: String?
        var confidence: Double?
        var createdAt: Int64?
        var updatedAt: Int64?
        var transfer: TransferMetadata?

        func toMemoryNote() throws -> MemoryNote {
            let now = localTimestamp()
            var meta = transfer
            meta?.externalAllowed = false
            let note = MemoryNote(
                id: id ?? UUID(),
                text: text,
                category: category ?? .semantic,
                source: source ?? "imported-note",
                createdAt: createdAt ?? now,
                updatedAt: updatedAt ?? now,
                confidence: confidence,
                transfer: meta
            )
            guard note.isValid else { throw DataError.invalidNotes }
            return note
        }
    }
}
