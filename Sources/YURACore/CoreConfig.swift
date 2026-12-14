import Foundation

/// Externalized runtime, persona, and environment configuration for YURA Core.
/// Keeps personal identity, tone, memory seeds, and research interests outside source code.
struct CoreConfig: Codable, Equatable {
    static let defaultAssistantName = "YURA Core"
    static let defaultOllamaPort: UInt16 = 11_436
    static let bundleIdentifier = "org.yuracore.desktop"
    static let appSupportDirectoryName = "YURA-Core"

    var assistantName: String = CoreConfig.defaultAssistantName
    var assistantAliases: [String] = ["yura core", "assistant"]
    var defaultPersonality: String = "Answer clearly, distinguish verified facts from assumptions, and follow explicit user instructions."
    var transferredVoiceGuidance: String = "Reply naturally and directly in the user's requested language. Avoid stock filler phrases or unrequested persona mimicry."
    var researchPhilosophy: String = "Investigate clear, testable questions with bounded local experiments and cited public sources."
    var researchInterests: [String] = []
    var ollamaPort: UInt16 = CoreConfig.defaultOllamaPort
    var defaultLanguage: String = "en"

    @MainActor static var current = CoreConfig()

    static func load(dataFolder: URL, bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) -> CoreConfig {
        var candidates: [URL] = []
        if let explicit = environment["YURA_CORE_CONFIG"], !explicit.isEmpty {
            candidates.append(URL(fileURLWithPath: explicit))
        }
        candidates.append(dataFolder.appendingPathComponent("config/core.json"))
        if let bundled = bundle.url(forResource: "core.example", withExtension: "json", subdirectory: "config") {
            candidates.append(bundled)
        }
        var loaded = CoreConfig()
        for url in candidates {
            if let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode(CoreConfig.self, from: data) {
                loaded = decoded
                break
            }
        }
        if let portText = environment["YURA_CORE_OLLAMA_PORT"],
           let port = UInt16(portText), port > 0 {
            loaded.ollamaPort = port
        }
        if loaded.assistantName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            loaded.assistantName = defaultAssistantName
        }
        return loaded
    }
}

enum CoreStorageError: LocalizedError {
    case personalDataDirectoryBlocked(String)

    var errorDescription: String? {
        switch self {
        case .personalDataDirectoryBlocked(let path):
            "Refusing to access YURA Personal data directory (\(path)). Set YURA_CORE_DATA_DIR to a separate directory."
        }
    }
}

enum CoreStoragePaths {
    static func resolveDataFolder(
        fileManager: FileManager = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> URL {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let personalFolder = support.appendingPathComponent("YURA", isDirectory: true).standardizedFileURL.path
        let candidate: URL
        if let override = environment["YURA_CORE_DATA_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            candidate = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            candidate = support.appendingPathComponent(CoreConfig.appSupportDirectoryName, isDirectory: true)
        }
        let normalized = candidate.standardizedFileURL.path
        if normalized == personalFolder || normalized.hasPrefix(personalFolder + "/") {
            throw CoreStorageError.personalDataDirectoryBlocked(normalized)
        }
        return candidate
    }
}
