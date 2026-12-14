import Foundation

enum OpenCodeEngineError: LocalizedError {
    case executableMissing
    case isolationUnavailable
    case invalidResponse
    case failed

    var errorDescription: String? {
        switch self {
        case .executableMissing:
            CoreL10n.text(ja: "OpenCode CLIが見つかりません。", en: "OpenCode CLI was not found.")
        case .isolationUnavailable:
            CoreL10n.text(ja: "YURA Core用の隔離されたOpenCode環境を起動できませんでした。", en: "Could not start the sandboxed OpenCode environment for YURA Core.")
        case .invalidResponse:
            CoreL10n.text(ja: "OpenCodeのローカルモデル設定を確認できませんでした。", en: "Could not verify the local model configuration for OpenCode.")
        case .failed:
            CoreL10n.text(ja: "OpenCodeで依頼の処理に失敗しました。", en: "OpenCode failed to process the request.")
        }
    }
}

@MainActor
final class OpenCodeEngine: EngineAdapter {
    let id: EngineID = .openCode
    private let service: OllamaService
    private let executable: URL?
    private var task: Task<String, Error>?
    private var activeSession: OpenCodeSession?

    init(service: OllamaService, executable: URL? = nil) {
        self.service = service
        self.executable = executable
    }

    func models() async throws -> [EngineModel] {
        let executable = try findExecutable()
        let names = try await service.listModels()
        if let name = names.first {
            let session = try OpenCodeSession(executable: executable, service: service, model: name)
            try await session.perform { try await session.prepare() }
        }
        return names.map { EngineModel(id: $0, title: $0) }
    }

    func run(prompt: String, model: String, onUpdate: @escaping (EngineUpdate) -> Void) async throws -> String {
        guard task == nil else { throw EngineError.busy }
        try Task.checkCancellation()
        let executable = try findExecutable()
        let worker = Task {
            try await service.validate(model: model)
            try Task.checkCancellation()
            let session = try OpenCodeSession(executable: executable, service: service, model: model)
            activeSession = session
            defer { activeSession = nil }
            return try await session.perform {
                try await session.prepare()
                onUpdate(.model(model))
                onUpdate(.working)
                return try await session.prompt(prompt) { onUpdate(.response($0)) }
            }
        }
        task = worker
        defer { task = nil }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    func cancel() {
        if let activeSession {
            activeSession.cancel()
        } else {
            task?.cancel()
        }
    }

    private func findExecutable() throws -> URL {
        let files = FileManager.default
        let candidates = [
            files.homeDirectoryForCurrentUser.appendingPathComponent(".opencode/bin/opencode"),
            URL(fileURLWithPath: "/opt/homebrew/bin/opencode"),
            URL(fileURLWithPath: "/usr/local/bin/opencode")
        ]
        guard let selected = executable ?? candidates.first(where: { files.isExecutableFile(atPath: $0.path) }),
              files.isExecutableFile(atPath: selected.path) else {
            throw OpenCodeEngineError.executableMissing
        }
        return selected.resolvingSymlinksInPath()
    }
}

@MainActor
private final class OpenCodeSession {
    private static let provider = "yura-core-local"
    private static let alias = "selected-model"
    private static var modelID: String { "\(provider)/\(alias)" }

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let root: URL
    private let workspace: URL
    private var lines: AsyncLineSequence<FileHandle.AsyncBytes>.AsyncIterator?
    private var deadline: Task<Void, Never>?
    private var failure: (any Error)?
    private var cancelled = false
    private var sessionID: String?
    private var promptStarted = false

    init(executable: URL, service: OllamaService, model: String) throws {
        let files = FileManager.default
        // Foundation can preserve /var, but Seatbelt matches the real /private/var path.
        guard let tempPath = realpath(files.temporaryDirectory.path, nil) else {
            throw OpenCodeEngineError.isolationUnavailable
        }
        defer { free(tempPath) }
        root = URL(fileURLWithPath: String(cString: tempPath), isDirectory: true)
            .appendingPathComponent("YURACore-OpenCode-\(UUID().uuidString)", isDirectory: true)
        workspace = root.appendingPathComponent("workspace", isDirectory: true)
        let configuration = root.appendingPathComponent("config", isDirectory: true)
        let globalConfiguration = configuration.appendingPathComponent("opencode", isDirectory: true)
        let configFile = globalConfiguration.appendingPathComponent("opencode.json")
        let catalog = root.appendingPathComponent("models.json")

        do {
            try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try files.createDirectory(at: workspace, withIntermediateDirectories: false)
            try files.createDirectory(at: globalConfiguration, withIntermediateDirectories: true)
            try Self.config(model: model, endpoint: service.compatibleEndpoint).write(to: configFile)
            try Data("{}".utf8).write(to: catalog)
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            process.arguments = ["-p", try Self.sandbox(executable: executable, root: root), executable.path, "acp"]
            process.currentDirectoryURL = workspace
            process.environment = [
                "HOME": root.path,
                "XDG_CONFIG_HOME": configuration.path,
                "XDG_DATA_HOME": root.appendingPathComponent("data").path,
                "XDG_CACHE_HOME": root.appendingPathComponent("cache").path,
                "XDG_STATE_HOME": root.appendingPathComponent("state").path,
                "TMPDIR": root.path,
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "LANG": "en_US.UTF-8",
                "OPENCODE_CONFIG": configFile.path,
                "OPENCODE_MODELS_PATH": catalog.path,
                "OPENCODE_DISABLE_MODELS_FETCH": "1",
                "OPENCODE_DISABLE_FILEWATCHER": "1",
                "OPENCODE_SERVER_PASSWORD": UUID().uuidString
            ]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try process.run()
            lines = output.fileHandleForReading.bytes.lines.makeAsyncIterator()
        } catch {
            try? files.removeItem(at: root)
            throw OpenCodeEngineError.isolationUnavailable
        }
    }

    func perform<Result: Sendable>(_ operation: @escaping @MainActor () async throws -> Result) async throws -> Result {
        let worker = Task { @MainActor in
            let result: Swift.Result<Result, Error>
            do {
                result = .success(try await operation())
            } catch {
                result = .failure(error)
            }
            await close()
            return try result.get()
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    func prepare() async throws {
        setDeadline(.seconds(15), reason: OpenCodeEngineError.isolationUnavailable)
        try request(id: 1, method: "initialize", params: [
            "protocolVersion": 1, "clientCapabilities": [:],
            "clientInfo": ["name": "yura-core", "version": "0.6.0"]
        ])
        guard try await response(id: 1)["protocolVersion"] as? Int == 1 else {
            throw OpenCodeEngineError.isolationUnavailable
        }
        try request(id: 2, method: "session/new", params: ["cwd": workspace.path, "mcpServers": []])
        let session = try await response(id: 2)
        let options = session["configOptions"] as? [[String: Any]]
        let model = options?.first { $0["category"] as? String == "model" }
        let values = (model?["options"] as? [[String: Any]])?.compactMap { $0["value"] as? String }
        guard let sessionID = session["sessionId"] as? String,
              model?["currentValue"] as? String == Self.modelID,
              values == [Self.modelID] else {
            throw OpenCodeEngineError.invalidResponse
        }
        self.sessionID = sessionID
    }

    func prompt(_ prompt: String, onText: (String) -> Void) async throws -> String {
        if cancelled { throw CancellationError() }
        guard let sessionID else { throw OpenCodeEngineError.invalidResponse }
        setDeadline(.seconds(300), reason: EngineError.timeout)
        promptStarted = true
        try request(id: 3, method: "session/prompt", params: [
            "sessionId": sessionID,
            "prompt": [["type": "text", "text": prompt]]
        ])

        var text = ""
        while true {
            let message = try await nextMessage()
            if message["id"] as? Int == 3 {
                let result = message["result"] as? [String: Any]
                let reason = result?["stopReason"] as? String
                if cancelled || reason == "cancelled" { throw CancellationError() }
                guard reason == "end_turn" || reason == "max_tokens" else { throw OpenCodeEngineError.failed }
                let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !answer.isEmpty else { throw LocalEngineError.emptyResponse }
                return answer
            }
            guard !cancelled, message["method"] as? String == "session/update",
                  let params = message["params"] as? [String: Any],
                  params["sessionId"] as? String == sessionID,
                  let update = params["update"] as? [String: Any] else { continue }
            switch update["sessionUpdate"] as? String {
            case "agent_message_chunk":
                guard let content = update["content"] as? [String: Any],
                      content["type"] as? String == "text",
                      let delta = content["text"] as? String, !delta.isEmpty else { continue }
                text.append(delta)
                onText(text)
            case "tool_call":
                throw OpenCodeEngineError.failed
            default:
                continue
            }
        }
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        guard promptStarted, let sessionID else {
            stop(CancellationError())
            return
        }
        do {
            try send([
                "jsonrpc": "2.0", "method": "session/cancel",
                "params": ["sessionId": sessionID]
            ])
            setDeadline(.seconds(8), reason: CancellationError())
        } catch {
            stop(CancellationError())
        }
    }

    private func close() async {
        deadline?.cancel()
        try? input.fileHandleForWriting.close()
        let process = process
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        await Task.detached { process.waitUntilExit() }.value
        watchdog.cancel()
        try? FileManager.default.removeItem(at: root)
    }

    private func setDeadline(_ time: Duration, reason: any Error) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            try? await Task.sleep(for: time)
            if !Task.isCancelled { self?.stop(reason) }
        }
    }

    private func stop(_ reason: any Error) {
        failure = reason
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    private func request(id: Int, method: String, params: [String: Any]) throws {
        try send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
    }

    private func send(_ message: [String: Any]) throws {
        if let failure { throw failure }
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        do {
            try input.fileHandleForWriting.write(contentsOf: data)
        } catch {
            throw OpenCodeEngineError.isolationUnavailable
        }
    }

    private func response(id: Int) async throws -> [String: Any] {
        while true {
            let message = try await nextMessage()
            guard message["id"] as? Int == id else { continue }
            guard let result = message["result"] as? [String: Any] else {
                throw OpenCodeEngineError.invalidResponse
            }
            return result
        }
    }

    private func nextMessage() async throws -> [String: Any] {
        guard var iterator = lines else { throw OpenCodeEngineError.isolationUnavailable }
        while let line = try await iterator.next() {
            if let failure { throw failure }
            guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                continue
            }
            if let method = message["method"] as? String, let id = message["id"] {
                if method == "session/request_permission" {
                    try send(["jsonrpc": "2.0", "id": id, "result": ["outcome": ["outcome": "cancelled"]]])
                } else {
                    try send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unavailable in YURA Core"]])
                }
                continue
            }
            lines = iterator
            return message
        }
        if let failure { throw failure }
        if cancelled { throw CancellationError() }
        throw OpenCodeEngineError.isolationUnavailable
    }

    private static func config(model: String, endpoint: String) throws -> Data {
        var policies = [
            "provider.use", "integration.use", "integration.connect",
            "tool.use", "mcp.use", "skill.use", "websearch.use"
        ].map { ["action": $0, "resource": "*", "effect": "deny"] }
        policies += ["provider.use", "integration.use"].map { ["action": $0, "resource": provider, "effect": "allow"] }
        let config: [String: Any] = [
            "model": modelID,
            "update": "disable",
            "snapshots": false,
            "automations": false,
            "agents": ["title": ["disabled": true]],
            "permissions": [["action": "*", "resource": "*", "effect": "deny"]],
            "policies": policies,
            "providers": [
                provider: [
                    "name": "YURA Core Local Ollama",
                    "package": "@opencode/ai/providers/openai-compatible",
                    "settings": ["baseURL": endpoint],
                    "models": [
                        alias: [
                            "modelID": model,
                            "name": model,
                            "capabilities": ["toolCall": false],
                            "limit": ["context": 8_192, "output": 2_048]
                        ]
                    ]
                ]
            ]
        ]
        return try JSONSerialization.data(withJSONObject: config)
    }

    private static func sandbox(executable: URL, root: URL) throws -> String {
        let binary = try quoted(executable.path)
        let directory = try quoted(root.path)
        // OpenCode 2's ACP CLI starts a private loopback HTTP server on an ephemeral port.
        // Its only inference provider is the verified YURA Ollama endpoint.
        return """
        (version 1)
        (deny default)
        (import "system.sb")
        (deny network*)
        (allow network-bind (local tcp "localhost:*"))
        (allow network-inbound (local tcp "localhost:*") (remote tcp "localhost:*"))
        (allow network-outbound (remote tcp "localhost:*"))
        (allow process-fork)
        (allow process-exec (literal \(binary)))
        (allow file-map-executable (literal \(binary)))
        (allow file-read* (literal \(binary)) (subpath \(directory)) (literal "/dev/null") (literal "/dev/urandom"))
        (allow file-write* (subpath \(directory)))
        """
    }

    private static func quoted(_ value: String) throws -> String {
        let json = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: json, as: UTF8.self)
    }
}
