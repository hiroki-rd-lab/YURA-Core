import CryptoKit
import Darwin
import Foundation

struct WorkspaceEntry: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case file, directory }
    let path: String
    let kind: Kind
    let bytes: Int
}

struct WorkspaceDocument: Codable, Equatable, Sendable {
    let path: String
    let text: String
    let bytes: Int
    let sha256: String
}

struct WorkspaceMatch: Codable, Equatable, Sendable {
    let path: String
    let line: Int?
    let excerpt: String
}

struct WorkspaceArtifact: Codable, Equatable, Sendable {
    let path: String
    let bytes: Int
    let sha256: String
}

struct WorkspaceEdit: Codable, Equatable, Sendable {
    let id: UUID
    let sourcePath: String
    let sourceSHA256: String
    let destinationPath: String
    let text: String
}

enum WorkspaceError: LocalizedError, Equatable {
    case invalidPath, forbidden, notFound, exists, invalidText, tooLarge, changed, invalidQuery
    case system(Int32)

    var errorDescription: String? {
        switch self {
        case .invalidPath: CoreL10n.text(ja: "専用領域内の相対パスを指定してください。", en: "Specify a relative path inside the workspace.")
        case .forbidden: CoreL10n.text(ja: "許可された通常のファイルまたはフォルダを開けません。", en: "Cannot open a regular file or folder at this path.")
        case .notFound: CoreL10n.text(ja: "指定したファイルまたはフォルダがありません。", en: "The specified file or folder does not exist.")
        case .exists: CoreL10n.text(ja: "その名前はすでに使われています。別の名前を指定してください。", en: "That name already exists. Choose a different path.")
        case .invalidText: CoreL10n.text(ja: "UTF-8のMarkdownまたはテキスト資料を指定してください。", en: "Provide UTF-8 Markdown or plain text content.")
        case .tooLarge: CoreL10n.text(ja: "一度に扱えるテキストは256 KiBまでです。", en: "Text size exceeds the 256 KiB limit.")
        case .changed: CoreL10n.text(ja: "確認後に保存先またはファイルが変わりました。操作と成果物を確認してください。", en: "Destination or file changed after confirmation.")
        case .invalidQuery: CoreL10n.text(ja: "検索語を1〜128文字で指定してください。", en: "Search query must be 1 to 128 characters.")
        case .system(let code): CoreL10n.text(ja: "専用領域のファイル操作に失敗しました（macOSエラー \(code)）。", en: "Workspace file operation failed (macOS error \(code)).")
        }
    }
}

/// Local tools confined to the workspace selected by the app, independent of model and engine.
struct WorkspaceTools: Sendable {
    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    private static let maxTextBytes = 256 * 1024
    private static let maxPathDepth = 16
    private static let textExtensions: Set<String> = ["md", "markdown", "txt", "text"]
    private static let researchExtensions: Set<String> = ["md", "markdown", "txt", "text", "html", "css", "js", "cjs", "json", "csv", "py", "glsl", "wgsl"]
    static let maximumResearchIndexBytes = 16 * 1_024 * 1_024
    let root: URL

    func validatePath(_ path: String, allowsRoot: Bool = false) throws {
        _ = try Self.components(path, allowsRoot: allowsRoot)
    }

    func prepare() throws {
        let descriptor = try openRoot(create: true)
        Darwin.close(descriptor)
    }

    func list(path: String = "") throws -> [WorkspaceEntry] {
        let components = try Self.components(path, allowsRoot: true)
        return try withDirectory(components) { descriptor, device in
            try entries(in: descriptor, device: device, components: components, limit: 300)
        }
    }

    func listResearchArtifacts(path: String, limit: Int) throws -> [WorkspaceEntry] {
        let components = try Self.components(path, allowsRoot: true)
        return try withDirectory(components) { descriptor, device in
            try entries(in: descriptor, device: device, components: components, limit: limit,
                        visitLimit: limit * 2, requireComplete: true)
        }
    }

    func read(path: String) throws -> WorkspaceDocument {
        try withFileLocation(path) { parent, device, components in
            try readDocument(parent: parent, device: device, components: components)
        }
    }

    func readResearchArtifact(path: String, maxBytes: Int = 256 * 1024) throws -> WorkspaceDocument {
        guard (1...Self.maximumResearchIndexBytes).contains(maxBytes) else { throw WorkspaceError.tooLarge }
        return try withFileLocation(path, extensions: Self.researchExtensions) { parent, device, components in
            try readDocument(parent: parent, device: device, components: components, maxBytes: maxBytes)
        }
    }

    func search(query: String, path: String = "") throws -> [WorkspaceMatch] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(term.count) else { throw WorkspaceError.invalidQuery }
        var pending = [try Self.components(path, allowsRoot: true)]
        var matches: [WorkspaceMatch] = []
        var scanned = 0
        var visited = 0
        while let directory = pending.popLast(), scanned < 120, visited < 24, matches.count < 32 {
            try Task.checkCancellation()
            visited += 1
            let children = try withDirectory(directory) { descriptor, device in
                try entries(in: descriptor, device: device, components: directory, limit: 150)
            }
            for entry in children {
                try Task.checkCancellation()
                guard scanned < 120, matches.count < 32 else { break }
                if entry.kind == .directory {
                    if directory.count < Self.maxPathDepth - 1, pending.count < 24 {
                        pending.append(try Self.components(entry.path))
                    }
                    continue
                }
                guard Self.isTextPath(entry.path) else { continue }
                scanned += 1
                let document: WorkspaceDocument
                do {
                    document = try read(path: entry.path)
                } catch let error as WorkspaceError {
                    switch error {
                    case .notFound, .changed, .invalidText, .tooLarge, .forbidden: continue
                    default: throw error
                    }
                }
                if entry.path.localizedStandardContains(term) {
                    matches.append(.init(path: entry.path, line: nil, excerpt: String(entry.path.prefix(220))))
                }
                for (index, line) in document.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                    guard matches.count < 32 else { break }
                    let value = String(line)
                    if let range = value.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) {
                        let start = value.index(range.lowerBound, offsetBy: -50, limitedBy: value.startIndex) ?? value.startIndex
                        matches.append(.init(path: entry.path, line: index + 1, excerpt: String(value[start...].prefix(220))))
                    }
                }
            }
        }
        return matches
    }

    func create(path: String, text: String) throws -> WorkspaceArtifact {
        try withFileLocation(path) { parent, device, components in
            try publish(text: text, parent: parent, device: device, components: components)
        }
    }

    func createResearchArtifact(path: String, text: String) throws -> WorkspaceArtifact {
        try withFileLocation(path, extensions: Self.researchExtensions) { parent, device, components in
            try publish(text: text, parent: parent, device: device, components: components)
        }
    }

    func saveResearchIndex(_ text: String, previousSHA256: String?) throws {
        let limit = Self.maximumResearchIndexBytes
        try withFileLocation("research.json", extensions: Self.researchExtensions) { parent, device, components in
            _ = try publish(text: text, parent: parent, device: device, components: components,
                            maxBytes: limit, previousSHA256: previousSHA256)
        }
    }

    func createDirectory(path: String) throws -> WorkspaceEntry {
        let components = try Self.components(path)
        let parentPath = Array(components.dropLast())
        return try withDirectory(parentPath) { parent, device in
            try Task.checkCancellation()
            try assertAttached(parent, components: parentPath)
            let name = components[components.count - 1]
            guard mkdirat(parent, name, 0o700) == 0 else { throw Self.error(errno) }
            let created = try Self.statEntry(parent, name)
            guard Self.isDirectory(created), Self.allowed(created, on: device) else { throw WorkspaceError.changed }
            try assertAttached(parent, components: parentPath)
            return .init(path: path, kind: .directory, bytes: 0)
        }
    }

    /// Edits are new, verified sibling revisions. An existing file is never replaced implicitly.
    func prepareEdit(path: String, expectedSHA256: String, text: String) throws -> WorkspaceEdit {
        guard text.utf8.count <= Self.maxTextBytes else { throw WorkspaceError.tooLarge }
        guard Self.textExtensions.contains((path as NSString).pathExtension.lowercased()) else { throw WorkspaceError.invalidPath }
        let sha256 = expectedSHA256.lowercased()
        guard sha256.utf8.count == 64, sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw WorkspaceError.changed
        }
        let id = UUID()
        let destination = try Self.revisionPath(source: path, id: id)
        return .init(id: id, sourcePath: path, sourceSHA256: sha256, destinationPath: destination, text: text)
    }

    func applyEdit(_ edit: WorkspaceEdit) throws -> WorkspaceArtifact {
        guard try Self.revisionPath(source: edit.sourcePath, id: edit.id) == edit.destinationPath else {
            throw WorkspaceError.invalidPath
        }
        return try withFileLocation(edit.sourcePath) { parent, device, source in
            let original = try readDocument(parent: parent, device: device, components: source)
            guard original.sha256 == edit.sourceSHA256 else { throw WorkspaceError.changed }
            let destination = try Self.components(edit.destinationPath)
            return try publish(text: edit.text, parent: parent, device: device, components: destination)
        }
    }

    private static func revisionPath(source: String, id: UUID) throws -> String {
        var components = try components(source)
        let name = components.removeLast() as NSString
        let prefix = String(name.deletingPathExtension.prefix(60))
        let revision = prefix + ".rev-" + id.uuidString.lowercased() + "." + name.pathExtension
        let path = (components + [revision]).joined(separator: "/")
        _ = try Self.components(path)
        return path
    }

    private func withFileLocation<T>(_ path: String, extensions: Set<String> = Self.textExtensions,
                                     perform: (Int32, dev_t, [String]) throws -> T) throws -> T {
        let components = try Self.components(path)
        guard extensions.contains((path as NSString).pathExtension.lowercased()) else { throw WorkspaceError.invalidText }
        return try withDirectory(Array(components.dropLast())) { descriptor, device in
            try perform(descriptor, device, components)
        }
    }

    private func withDirectory<T>(_ path: [String], perform: (Int32, dev_t) throws -> T) throws -> T {
        let (descriptor, device) = try openDirectory(path)
        defer { Darwin.close(descriptor) }
        return try perform(descriptor, device)
    }

    private func openDirectory(_ path: [String]) throws -> (Int32, dev_t) {
        var descriptor = try openRoot()
        do {
            let device = try Self.statDescriptor(descriptor).st_dev
            for component in path {
                let next = openat(descriptor, component, Self.directoryFlags)
                guard next >= 0 else { throw Self.error(errno) }
                Darwin.close(descriptor)
                descriptor = next
                guard Self.allowed(try Self.statDescriptor(descriptor), on: device) else { throw WorkspaceError.forbidden }
            }
            return (descriptor, device)
        } catch {
            Darwin.close(descriptor)
            throw error
        }
    }

    private func openRoot(create: Bool = false) throws -> Int32 {
        let names = root.pathComponents
        guard root.isFileURL, names.first == "/", names.count > 1,
              names.dropFirst().allSatisfy({ $0 != "." && $0 != ".." && !$0.utf8.contains(0) }) else {
            throw WorkspaceError.invalidPath
        }
        var descriptor = Darwin.open("/", Self.directoryFlags)
        guard descriptor >= 0 else { throw Self.error(errno) }
        do {
            for index in 1..<names.count {
                let name = names[index]
                var next = openat(descriptor, name, Self.directoryFlags)
                if next < 0, errno == ENOENT, index == names.count - 1, create {
                    if mkdirat(descriptor, name, 0o700) != 0, errno != EEXIST { throw Self.error(errno) }
                    next = openat(descriptor, name, Self.directoryFlags)
                }
                guard next >= 0 else { throw Self.error(errno) }
                Darwin.close(descriptor)
                descriptor = next
            }
            let info = try Self.statDescriptor(descriptor)
            guard Self.isDirectory(info), info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
                throw WorkspaceError.forbidden
            }
            return descriptor
        } catch {
            Darwin.close(descriptor)
            throw error
        }
    }

    /// Confirm the descriptor still refers to the authorized relative directory before I/O.
    private func assertAttached(_ descriptor: Int32, components: [String]) throws {
        let pinned = try Self.statDescriptor(descriptor)
        let (current, _) = try openDirectory(components)
        defer { Darwin.close(current) }
        guard Self.sameObject(pinned, try Self.statDescriptor(current)) else { throw WorkspaceError.changed }
    }

    private func entries(in descriptor: Int32, device: dev_t, components: [String], limit: Int,
                         visitLimit: Int = 1_000, requireComplete: Bool = false) throws -> [WorkspaceEntry] {
        try assertAttached(descriptor, components: components)
        let duplicate = fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
        guard duplicate >= 0 else { throw Self.error(errno) }
        guard let stream = fdopendir(duplicate) else {
            let code = errno
            Darwin.close(duplicate)
            throw Self.error(code)
        }
        defer { closedir(stream) }
        var result: [WorkspaceEntry] = []
        var visited = 0
        while result.count < limit, visited < visitLimit {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw Self.error(errno) }
                break
            }
            visited += 1
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(bytes: $0.prefix(length), encoding: .utf8) }
            guard let name, Self.validComponent(name),
                  let info = try? Self.statEntry(descriptor, name), Self.allowed(info, on: device) else { continue }
            let kind: WorkspaceEntry.Kind
            if Self.isDirectory(info) { kind = .directory }
            else if Self.isRegularSingleLink(info) { kind = .file }
            else { continue }
            result.append(.init(path: (components + [name]).joined(separator: "/"), kind: kind,
                                bytes: kind == .file ? Int(info.st_size) : 0))
        }
        if requireComplete, result.count == limit || visited == visitLimit { throw WorkspaceError.tooLarge }
        try assertAttached(descriptor, components: components)
        return result.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private func readDocument(parent: Int32, device: dev_t, components: [String],
                              maxBytes: Int = Self.maxTextBytes) throws -> WorkspaceDocument {
        try Task.checkCancellation()
        let parentPath = Array(components.dropLast())
        try assertAttached(parent, components: parentPath)
        let name = components[components.count - 1]
        let entry = try Self.statEntry(parent, name)
        guard Self.allowed(entry, on: device), Self.isRegularSingleLink(entry) else { throw WorkspaceError.forbidden }
        let descriptor = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw Self.error(errno) }
        defer { Darwin.close(descriptor) }
        let opened = try Self.statDescriptor(descriptor)
        guard Self.allowed(opened, on: device), Self.isRegularSingleLink(opened),
              Self.sameObject(entry, opened) else { throw WorkspaceError.changed }
        guard (0...off_t(maxBytes)).contains(opened.st_size) else { throw WorkspaceError.tooLarge }
        let data = try Self.readBytes(descriptor, maxBytes: maxBytes)
        guard Self.sameContents(opened, try Self.statDescriptor(descriptor)),
              Self.sameContents(opened, try Self.statEntry(parent, name)),
              data.count == Int(opened.st_size) else { throw WorkspaceError.changed }
        try assertAttached(parent, components: parentPath)
        guard let text = String(data: data, encoding: .utf8), !text.utf8.contains(0) else { throw WorkspaceError.invalidText }
        return .init(path: components.joined(separator: "/"), text: text, bytes: data.count, sha256: Self.digest(data))
    }

    private func publish(text: String, parent: Int32, device: dev_t, components: [String],
                         maxBytes: Int = Self.maxTextBytes, previousSHA256: String? = nil) throws -> WorkspaceArtifact {
        let bytes = Data(text.utf8)
        guard bytes.count <= maxBytes else { throw WorkspaceError.tooLarge }
        guard !bytes.contains(0) else { throw WorkspaceError.invalidText }
        let parentPath = Array(components.dropLast())
        try Task.checkCancellation()
        try assertAttached(parent, components: parentPath)
        let staged = ".yura-stage-" + UUID().uuidString.lowercased()
        let descriptor = openat(parent, staged, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Self.error(errno) }
        defer { Darwin.close(descriptor) }
        let opened = try Self.statDescriptor(descriptor)
        defer {
            if let remaining = try? Self.statEntry(parent, staged), Self.sameObject(opened, remaining) {
                _ = unlinkat(parent, staged, 0)
            }
        }
        try Self.writeAll(bytes, to: descriptor)
        guard fsync(descriptor) == 0, lseek(descriptor, 0, SEEK_SET) >= 0 else { throw Self.error(errno) }
        guard try Self.readBytes(descriptor, maxBytes: maxBytes) == bytes, Self.allowed(opened, on: device),
              Self.isRegularSingleLink(opened), Self.sameObject(opened, try Self.statEntry(parent, staged)) else {
            throw WorkspaceError.changed
        }
        try Task.checkCancellation()
        try assertAttached(parent, components: parentPath)
        let name = components[components.count - 1]
        if let previousSHA256 {
            let previous = try readDocument(parent: parent, device: device, components: components, maxBytes: maxBytes)
            guard previous.sha256 == previousSHA256 else { throw WorkspaceError.changed }
            guard renameat(parent, staged, parent, name) == 0 else { throw Self.error(errno) }
        } else {
            guard renameatx_np(parent, staged, parent, name, UInt32(RENAME_EXCL)) == 0 else { throw Self.error(errno) }
        }
        // An interrupted caller may already have a published file. Verification uses the original descriptor.
        let published = try Self.statEntry(parent, name)
        guard Self.sameContents(published, try Self.statDescriptor(descriptor)),
              Self.sameObject(published, opened), published.st_size == off_t(bytes.count),
              Self.isRegularSingleLink(published) else { throw WorkspaceError.changed }
        try assertAttached(parent, components: parentPath)
        return .init(path: components.joined(separator: "/"), bytes: bytes.count, sha256: Self.digest(bytes))
    }

    private static func readBytes(_ descriptor: Int32, maxBytes: Int = Self.maxTextBytes) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1_024)
        while true {
            try Task.checkCancellation()
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw error(errno)
            }
            guard count > 0 else { return data }
            guard data.count + count <= maxBytes else { throw WorkspaceError.tooLarge }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    private static func writeAll(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count {
                try Task.checkCancellation()
                let count = Darwin.write(descriptor, bytes.baseAddress?.advanced(by: written), bytes.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw error(errno)
                }
                guard count > 0 else { throw WorkspaceError.system(EIO) }
                written += count
            }
        }
    }

    private static func validComponent(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && name.utf8.count <= 240 &&
            !name.contains("/") && !name.contains("\\") &&
            name.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    private static func components(_ path: String, allowsRoot: Bool = false) throws -> [String] {
        if allowsRoot, path.isEmpty { return [] }
        let parts = path.components(separatedBy: "/")
        guard parts.count <= maxPathDepth, parts.allSatisfy(validComponent) else { throw WorkspaceError.invalidPath }
        return parts
    }

    private static func isTextPath(_ path: String) -> Bool {
        textExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    private static func statDescriptor(_ descriptor: Int32) throws -> stat {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw error(errno) }
        return info
    }

    private static func statEntry(_ parent: Int32, _ name: String) throws -> stat {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw error(errno) }
        return info
    }

    private static func allowed(_ info: stat, on device: dev_t) -> Bool {
        info.st_dev == device && info.st_uid == geteuid() && info.st_mode & 0o022 == 0
    }

    private static func isDirectory(_ info: stat) -> Bool { info.st_mode & S_IFMT == S_IFDIR }
    private static func isRegularSingleLink(_ info: stat) -> Bool { info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 }
    private static func sameObject(_ lhs: stat, _ rhs: stat) -> Bool { lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino }

    private static func sameContents(_ lhs: stat, _ rhs: stat) -> Bool {
        sameObject(lhs, rhs) && lhs.st_size == rhs.st_size && lhs.st_nlink == rhs.st_nlink &&
            lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec &&
            lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func error(_ code: Int32) -> WorkspaceError {
        switch code {
        case ENOENT: .notFound
        case ENOTDIR, ELOOP, EACCES, EPERM, EXDEV: .forbidden
        case EEXIST: .exists
        default: .system(code)
        }
    }
}
