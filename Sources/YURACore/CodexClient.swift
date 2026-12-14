import CoreFoundation
import Foundation

enum CodexAccount: Equatable {
    case chatGPT
    case signedOut
}

enum CodexUpdate {
    case working
    case text(String)
    case model(String)
}

enum CodexClientError: LocalizedError {
    case executableMissing
    case workspaceUnavailable
    case busy
    case signInRequired
    case unsupportedServer
    case connectionLost
    case timedOut
    case includedUsageUnconfirmed
    case paidCreditsAvailable
    case usageLimit
    case turnFailed
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .executableMissing: CoreL10n.text(ja: "Codex CLIが見つかりません。", en: "Codex CLI was not found.")
        case .workspaceUnavailable: CoreL10n.text(ja: "作業フォルダを開けませんでした。", en: "Could not open the Codex workspace folder.")
        case .busy: CoreL10n.text(ja: "前の依頼が終了するまでお待ちください。", en: "Wait until the previous request finishes.")
        case .signInRequired: CoreL10n.text(ja: "Codex CLIにChatGPTアカウントでログインしてください。", en: "Sign in to Codex CLI with your ChatGPT account.")
        case .unsupportedServer: CoreL10n.text(ja: "Codexで専用権限を設定できませんでした。Codex CLIのバージョンを確認してください。", en: "Could not configure Codex permissions. Check your Codex CLI version.")
        case .connectionLost: CoreL10n.text(ja: "Codexとの接続が切れました。", en: "Lost connection to Codex.")
        case .timedOut: CoreL10n.text(ja: "Codexからの応答がタイムアウトしました。", en: "Timed out waiting for a response from Codex.")
        case .includedUsageUnconfirmed: CoreL10n.text(ja: "ChatGPT契約内のCodex利用枠を確認できなかったため、送信を中止しました。", en: "Cancelled because included Codex usage could not be confirmed.")
        case .paidCreditsAvailable: CoreL10n.text(ja: "このアカウントでは追加クレジットが利用可能なため、送信を中止しました。", en: "Cancelled because paid credits are enabled on this account.")
        case .usageLimit: CoreL10n.text(ja: "Codexの利用上限に達しました。", en: "Codex usage limit reached.")
        case .turnFailed: CoreL10n.text(ja: "Codexでの依頼の処理に失敗しました。", en: "Codex failed to complete the request.")
        case .emptyResponse: CoreL10n.text(ja: "Codexから本文が返りませんでした。", en: "Codex returned an empty response.")
        }
    }
}

@MainActor
final class CodexClient {
    private let workspace: URL
    private let executable: URL?
    private var activeSession: CodexSession?

    init(workspace: URL, executable: URL? = nil) {
        self.workspace = workspace
        self.executable = executable
    }

    func availableModels() async throws -> [EngineModel] {
        let session = try makeSession()
        return try await using(session) {
            guard try await session.account() == .chatGPT else { throw CodexClientError.signInRequired }
            try await session.checkIncludedUsage()
            return try await session.availableModels()
        }
    }

    func run(prompt: String, model: String, onUpdate: @escaping (CodexUpdate) -> Void) async throws -> String {
        guard activeSession == nil else { throw CodexClientError.busy }
        let session = try makeSession()
        activeSession = session
        defer { activeSession = nil }

        return try await using(session) {
            guard try await session.account() == .chatGPT else {
                throw CodexClientError.signInRequired
            }
            return try await session.run(prompt: prompt, model: model, onUpdate: onUpdate)
        }
    }

    func cancel() {
        activeSession?.cancel()
    }

    private func using<Result: Sendable>(
        _ session: CodexSession,
        operation: @escaping @MainActor () async throws -> Result
    ) async throws -> Result {
        let worker = Task { @MainActor in
            let result: Swift.Result<Result, Error>
            do {
                result = .success(try await operation())
            } catch {
                result = .failure(error)
            }
            await session.close()
            return try result.get()
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            Task { @MainActor in session.cancel() }
        }
    }

    private func makeSession() throws -> CodexSession {
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent(".local/bin/codex"),
            URL(fileURLWithPath: "/Applications/Codex.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"),
            URL(fileURLWithPath: "/opt/homebrew/bin/codex"),
            URL(fileURLWithPath: "/usr/local/bin/codex")
        ]
        let selected = executable ?? candidates.first { files.isExecutableFile(atPath: $0.path) }
        guard let selected, files.isExecutableFile(atPath: selected.path) else {
            throw CodexClientError.executableMissing
        }

        do {
            try files.createDirectory(at: workspace, withIntermediateDirectories: true)
        } catch {
            throw CodexClientError.workspaceUnavailable
        }
        return try CodexSession(
            executable: selected.resolvingSymlinksInPath(),
            workspace: workspace.resolvingSymlinksInPath(),
            home: home
        )
    }
}

@MainActor
private final class CodexSession {
    private static let permission = "yura-read-only"

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let workspace: URL
    private var lines: AsyncLineSequence<FileHandle.AsyncBytes>.AsyncIterator?
    private var timeout: Task<Void, Never>?
    private var stopReason: (any Error)?
    private var cancellationRequested = false
    private var turnRequested = false
    private var threadID: String?
    private var turnID: String?
    private var interruptSent = false

    init(executable: URL, workspace: URL, home: URL) throws {
        self.workspace = workspace

        // The sandboxed filesystem helper needs to execute this resolved Codex binary.
        let workspaceRule = try Self.quoted(workspace.path) + #"="read""#
        let executableRule = try Self.quoted(executable.path) + #"="read""#
        let profile = """
        permissions.\(Self.permission)={filesystem={":minimal"="read",\(workspaceRule),\(executableRule)},network={enabled=false}}
        """
        let config = [
            #"model_provider="openai""#,
            #"chatgpt_base_url="https://chatgpt.com/backend-api/""#,
            #"approval_policy="never""#,
            #"service_tier="default""#,
            #"web_search="disabled""#,
            "mcp_servers={}",
            "notify=[]",
            "analytics.enabled=false",
            "project_doc_max_bytes=0",
            "skills.include_instructions=false",
            "skills.bundled.enabled=false",
            "shell_environment_policy.set={}",
            "shell_environment_policy.experimental_use_profile=false",
            "features.apps=false",
            "features.browser_use=false",
            "features.browser_use_external=false",
            "features.computer_use=false",
            "features.hooks=false",
            "features.image_generation=false",
            "features.plugins=false",
            "features.remote_plugin=false",
            "features.goals=false",
            "features.memories=false",
            "features.multi_agent=false",
            "features.shell_snapshot=false",
            "features.shell_tool=false",
            "features.skill_mcp_dependency_install=false",
            "features.fast_mode=false",
            "features.ultrafast_mode=false",
            "default_permissions=\(try Self.quoted(Self.permission))",
            profile
        ]
        process.executableURL = executable
        process.currentDirectoryURL = workspace
        process.arguments = ["app-server", "--stdio"] + config.flatMap { ["-c", $0] }
        process.environment = [
            "HOME": home.path,
            "USER": NSUserName(),
            "LOGNAME": NSUserName(),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR": FileManager.default.temporaryDirectory.path,
            "LANG": "en_US.UTF-8"
        ]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // A dead child in between RPC messages is an I/O failure.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        do {
            try process.run()
        } catch {
            throw CodexClientError.connectionLost
        }
        lines = output.fileHandleForReading.bytes.lines.makeAsyncIterator()
    }

    func account() async throws -> CodexAccount {
        limit(seconds: 20, reason: CodexClientError.timedOut)
        try send([
            "id": 1, "method": "initialize",
            "params": [
                "clientInfo": ["name": "yura", "title": "YURA", "version": "0.2.0"],
                "capabilities": ["experimentalApi": true]
            ]
        ])
        _ = try await response(id: 1)
        try send(["method": "initialized"])
        try send(["id": 2, "method": "account/read", "params": ["refreshToken": false]])
        let result = try await response(id: 2)
        let account = result["account"] as? [String: Any]
        return account?["type"] as? String == "chatgpt" ? .chatGPT : .signedOut
    }

    func availableModels() async throws -> [EngineModel] {
        var models: [EngineModel] = []
        var cursor: String?
        var visitedCursors = Set<String>()
        repeat {
            var params: [String: Any] = ["limit": 100, "includeHidden": false]
            if let cursor { params["cursor"] = cursor }
            limit(seconds: 20, reason: CodexClientError.timedOut)
            try send(["id": 3, "method": "model/list", "params": params])
            let result = try await response(id: 3)
            for item in result["data"] as? [[String: Any]] ?? [] {
                guard let model = item["model"] as? String, !model.isEmpty else { continue }
                let details = EngineModel(id: model, title: item["displayName"] as? String ?? model)
                if item["isDefault"] as? Bool == true {
                    models.insert(details, at: 0)
                } else {
                    models.append(details)
                }
            }
            cursor = result["nextCursor"] as? String
        } while cursor.map({ visitedCursors.insert($0).inserted }) == true && visitedCursors.count < 4
        return models
    }

    func run(prompt: String, model: String, onUpdate: (CodexUpdate) -> Void) async throws -> String {
        try checkCancellation()
        limit(seconds: 25, reason: CodexClientError.timedOut)
        onUpdate(.working)
        try send([
            "id": 3, "method": "thread/start",
            "params": [
                "cwd": workspace.path,
                "model": model,
                "modelProvider": "openai",
                "approvalPolicy": "never",
                "permissions": Self.permission,
                "ephemeral": true
            ]
        ])
        let result = try await response(id: 3)
        let thread = result["thread"] as? [String: Any]
        let profile = result["activePermissionProfile"] as? [String: Any]
        let sandbox = result["sandbox"] as? [String: Any]
        guard let threadID = thread?["id"] as? String,
              thread?["ephemeral"] as? Bool == true,
              result["model"] as? String == model,
              result["modelProvider"] as? String == "openai",
              result["approvalPolicy"] as? String == "never",
              profile?["id"] as? String == Self.permission,
              sandbox?["type"] as? String == "readOnly",
              sandbox?["networkAccess"] as? Bool == false else {
            throw CodexClientError.unsupportedServer
        }
        self.threadID = threadID
        onUpdate(.model(model))
        try checkCancellation()
        try await checkIncludedUsage()
        try checkCancellation()
        limit(seconds: 300, reason: CodexClientError.timedOut)
        turnRequested = true
        try send([
            "id": 5, "method": "turn/start",
            "params": [
                "threadId": threadID,
                "serviceTierForTurn": "default",
                "input": [["type": "text", "text": prompt]]
            ]
        ])
        return try await readTurn(threadID: threadID, onUpdate: onUpdate)
    }

    func checkIncludedUsage() async throws {
        limit(seconds: 20, reason: CodexClientError.includedUsageUnconfirmed)
        try send(["id": 4, "method": "account/rateLimits/read"])
        let result: [String: Any]
        do {
            result = try await response(id: 4)
        } catch CodexClientError.unsupportedServer {
            throw CodexClientError.includedUsageUnconfirmed
        }

        let buckets = result["rateLimitsByLimitId"] as? [String: Any]
        let legacyBucket = result["rateLimits"] as? [String: Any]
        // The legacy view can report a different bucket. Only accept the Codex quota.
        let bucket = buckets?["codex"] as? [String: Any]
            ?? (legacyBucket?["limitId"] as? String == "codex" ? legacyBucket : nil)
        let credits = bucket?["credits"] as? [String: Any]
        guard let hasCredits = credits?["hasCredits"] as? NSNumber,
              let unlimited = credits?["unlimited"] as? NSNumber,
              CFGetTypeID(hasCredits) == CFBooleanGetTypeID(),
              CFGetTypeID(unlimited) == CFBooleanGetTypeID() else {
            throw CodexClientError.includedUsageUnconfirmed
        }
        guard !hasCredits.boolValue, !unlimited.boolValue else {
            throw CodexClientError.paidCreditsAvailable
        }
        for key in ["primary", "secondary"] {
            let window = bucket?[key] as? [String: Any]
            guard let percent = window?["usedPercent"] as? NSNumber,
                  CFGetTypeID(percent) != CFBooleanGetTypeID(),
                  percent.doubleValue.isFinite,
                  percent.doubleValue >= 0 else {
                throw CodexClientError.includedUsageUnconfirmed
            }
            guard percent.doubleValue < 100 else { throw CodexClientError.usageLimit }
        }
        if let reached = bucket?["rateLimitReachedType"], !(reached is NSNull) {
            throw CodexClientError.usageLimit
        }
    }

    func cancel() {
        guard !cancellationRequested else { return }
        cancellationRequested = true
        guard turnRequested else {
            stop(reason: CancellationError())
            return
        }
        limit(seconds: 8, reason: CancellationError())
        requestInterrupt()
    }

    func close() async {
        timeout?.cancel()
        try? input.fileHandleForWriting.close()
        let process = process
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        await Task.detached { process.waitUntilExit() }.value
        watchdog.cancel()
    }

    private func readTurn(threadID: String, onUpdate: (CodexUpdate) -> Void) async throws -> String {
        var itemOrder = [String]()
        var texts = [String: String]()
        var commentary = Set<String>()

        func publish(_ id: String, _ text: String) {
            if texts[id] == nil { itemOrder.append(id) }
            texts[id] = text
            if !cancellationRequested { onUpdate(.text(answer())) }
        }

        func answer() -> String {
            itemOrder
                .filter { !commentary.contains($0) }
                .compactMap { texts[$0] }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
        }

        while true {
            let message = try await nextMessage()
            if message["id"] as? Int == 5 {
                guard let result = message["result"] as? [String: Any],
                      let turn = result["turn"] as? [String: Any] else {
                    try checkCancellation()
                    throw CodexClientError.turnFailed
                }
                self.turnID = turn["id"] as? String
                requestInterrupt()
                continue
            }
            guard let method = message["method"] as? String,
                  let params = message["params"] as? [String: Any],
                  params["threadId"] as? String == threadID else { continue }
            switch method {
            case "turn/started":
                let turn = params["turn"] as? [String: Any]
                self.turnID = turn?["id"] as? String
                requestInterrupt()
            case "item/started", "item/completed":
                guard let item = params["item"] as? [String: Any],
                      item["type"] as? String == "agentMessage",
                      let itemID = item["id"] as? String else { continue }
                if item["phase"] as? String == "commentary" { commentary.insert(itemID) }
                if method == "item/completed", let text = item["text"] as? String {
                    publish(itemID, text)
                }
            case "item/agentMessage/delta":
                guard let itemID = params["itemId"] as? String,
                      let delta = params["delta"] as? String,
                      !commentary.contains(itemID) else { continue }
                publish(itemID, (texts[itemID] ?? "") + delta)
            case "turn/completed":
                let turn = params["turn"] as? [String: Any]
                let status = turn?["status"] as? String
                try checkCancellation()
                if status == "interrupted" { throw CancellationError() }
                guard status == "completed" else {
                    let error = turn?["error"] as? [String: Any]
                    if error?["codexErrorInfo"] as? String == "usageLimitExceeded" {
                        throw CodexClientError.usageLimit
                    }
                    throw CodexClientError.turnFailed
                }
                let text = answer().trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw CodexClientError.emptyResponse }
                return text
            default:
                continue
            }
        }
    }

    private func requestInterrupt() {
        guard cancellationRequested, !interruptSent, let threadID, let turnID else { return }
        interruptSent = true
        do {
            try send(["id": 6, "method": "turn/interrupt", "params": ["threadId": threadID, "turnId": turnID]])
        } catch {
            stop(reason: CancellationError())
        }
    }

    private func checkCancellation() throws {
        if cancellationRequested { throw CancellationError() }
    }

    private func limit(seconds: Int, reason: any Error) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.stop(reason: reason) }
        }
    }

    private func stop(reason: any Error) {
        stopReason = reason
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    private func response(id: Int) async throws -> [String: Any] {
        while true {
            let message = try await nextMessage()
            guard message["id"] as? Int == id else { continue }
            guard let result = message["result"] as? [String: Any] else {
                throw CodexClientError.unsupportedServer
            }
            return result
        }
    }

    private func nextMessage() async throws -> [String: Any] {
        guard var iterator = lines else { throw CodexClientError.connectionLost }
        while let line = try await iterator.next() {
            if let reason = stopReason { throw reason }
            guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            // Never act on approval, credential, tool, or other requests from the server.
            if message["method"] != nil, let id = message["id"] {
                try send(["id": id, "error": ["code": -32601, "message": "Request unavailable in YURA"]])
                continue
            }
            lines = iterator
            return message
        }
        if let reason = stopReason { throw reason }
        try checkCancellation()
        throw CodexClientError.connectionLost
    }

    private func send(_ message: [String: Any]) throws {
        if let reason = stopReason { throw reason }
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        do {
            try input.fileHandleForWriting.write(contentsOf: data)
        } catch {
            throw CodexClientError.connectionLost
        }
    }

    private static func quoted(_ value: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}
