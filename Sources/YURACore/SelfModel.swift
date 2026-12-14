import Foundation

enum NetworkPathState: String, Encodable, Equatable {
    case checking
    case available
    case unavailable
    case requiresConnection
}

enum NetworkScope: String, Encodable, Equatable {
    case loopback
    case approvedExternal
    case none
}

struct SelfModel: Encodable, Equatable {
    var appVersion: String
    var engine: EngineID?
    var model: String?
    var connection: EngineConnection
    var networkPath: NetworkPathState
    var networkScope: NetworkScope
    var storageAvailable: Bool
    var conversationHistory: Bool
    var savedMemories: Bool
    var automaticMemoryWrite: Bool
    var directFileTools: Bool
    var researchLabAvailable: Bool
    var localVoiceInput: Bool
    var localSpeech: Bool
    var externalApprovalRequired: Bool
    var availableFunctions: [String]
    var unavailableFunctions: [String]
    var constraints: [String]

    init(
        appVersion: String,
        engine: EngineID?,
        model: String?,
        connection: EngineConnection,
        networkPath: NetworkPathState,
        networkScope: NetworkScope,
        storageAvailable: Bool,
        directFileTools: Bool,
        researchLabAvailable: Bool,
        localVoiceInput: Bool,
        localSpeech: Bool,
        automaticMemoryWrite: Bool = false,
        externalApprovalRequired: Bool = true
    ) {
        self.appVersion = appVersion
        self.engine = engine
        self.model = model
        self.connection = connection
        self.networkPath = networkPath
        self.networkScope = networkScope
        self.storageAvailable = storageAvailable
        self.conversationHistory = storageAvailable
        self.savedMemories = storageAvailable
        self.automaticMemoryWrite = automaticMemoryWrite
        self.directFileTools = directFileTools
        self.researchLabAvailable = researchLabAvailable
        self.localVoiceInput = localVoiceInput
        self.localSpeech = localSpeech
        self.externalApprovalRequired = externalApprovalRequired

        var supported: [String] = []
        var unsupported: [String] = []

        if storageAvailable {
            supported.append("Local conversation history and manual memory curation")
        } else {
            unsupported.append("Local persistence is unavailable")
        }
        if directFileTools {
            supported.append("Approval-gated workspace tools in the Task folder")
        } else {
            unsupported.append("Direct workspace file modification from chat")
        }
        if researchLabAvailable {
            supported.append("Bounded Research Lab experiments and source archive")
        } else {
            unsupported.append("Research Lab archive")
        }
        if localVoiceInput || localSpeech {
            supported.append("Local speech input / playback controls")
        } else {
            unsupported.append("On-device speech synthesis or recognition")
        }
        if !automaticMemoryWrite {
            unsupported.append("Automatic memory writes directly from chat responses")
        }

        self.availableFunctions = supported
        self.unavailableFunctions = unsupported
        self.constraints = [
            "Text responses cannot directly edit files, execute shell commands, or access unapproved URLs.",
            "External model submissions require explicit payload preview and approval per request.",
            "Persistent memories require user review before saving."
        ]
    }

    var turnFacts: [String] {
        var facts = [
            "App version: \(appVersion)",
            "Storage: \(storageAvailable ? "available" : "unavailable")",
            "Automatic memory writes from chat: \(automaticMemoryWrite ? "enabled" : "disabled (user review required)")",
            "Workspace file tools from chat: \(directFileTools ? "available in Task mode only" : "unavailable")",
            "External submission approval: \(externalApprovalRequired ? "required" : "not required")"
        ]
        if let engine {
            facts.append("Engine: \(engine.title)\(model.map { " (\($0))" } ?? "") [\(connection.rawValue)]")
        }
        return facts
    }

    static func isRelevant(to prompt: String) -> Bool {
        let pattern = #"(?i)(?:version|バージョン|engine|エンジン|model|モデル|接続|network|ネットワーク|memory|記憶|保存|権限|permission|機能|capability|self\s*model|できること|できないこと|yura\s*core)"#
        return prompt.range(of: pattern, options: .regularExpression) != nil
    }

    static func requestsMemoryRegistration(_ prompt: String) -> Bool {
        let pattern = #"(?i)(?:(?:記憶|メモリ|永続)(?:に|へ).{0,16}(?:保存|登録|覚え|記憶し|残し|書き込)|save.{0,16}memory|remember\s+this)"#
        return prompt.range(of: pattern, options: .regularExpression) != nil
    }
}
