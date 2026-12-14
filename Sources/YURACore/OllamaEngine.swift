import Foundation

enum LocalEngineError: LocalizedError {
    case ollamaUnavailable
    case invalidOllamaResponse
    case modelUnavailable
    case emptyResponse
    case busy
    case timedOut

    var errorDescription: String? {
        switch self {
        case .ollamaUnavailable:
            CoreL10n.text(ja: "YURA Core用のOllamaに接続できませんでした。", en: "Could not connect to Ollama for YURA Core.")
        case .invalidOllamaResponse:
            CoreL10n.text(ja: "ローカルOllamaの応答を処理できませんでした。", en: "Could not process the response from local Ollama.")
        case .modelUnavailable:
            CoreL10n.text(ja: "選択されたローカル対話モデルを利用できません。", en: "The selected local chat model is unavailable.")
        case .emptyResponse:
            CoreL10n.text(ja: "モデルから本文が返りませんでした。", en: "The model returned an empty response.")
        case .busy:
            CoreL10n.text(ja: "前の依頼が終了するまでお待ちください。", en: "Wait until the previous request finishes.")
        case .timedOut:
            CoreL10n.text(ja: "ローカルモデルの応答がタイムアウトしました。", en: "The local model response timed out.")
        }
    }
}

@MainActor
final class OllamaEngine: StructuredEngineAdapter {
    let id: EngineID = .local
    private let service: OllamaService
    private var request: Task<String, Error>?

    init(service: OllamaService) {
        self.service = service
    }

    var usage: OllamaService.Usage { service.usage }

    func models() async throws -> [EngineModel] {
        try await service.listModels().map { EngineModel(id: $0, title: $0) }
    }

    func run(prompt: String, model: String, onUpdate: @escaping (EngineUpdate) -> Void) async throws -> String {
        try await run(prompt: prompt, model: model, format: nil, onUpdate: onUpdate)
    }

    func run(prompt: String, model: String, schema: Data, onUpdate: @escaping (EngineUpdate) -> Void) async throws -> String {
        try await run(prompt: prompt, model: model, format: schema, onUpdate: onUpdate)
    }

    private func run(prompt: String, model: String, format: Data?,
                     onUpdate: @escaping (EngineUpdate) -> Void) async throws -> String {
        guard request == nil else { throw LocalEngineError.busy }
        try Task.checkCancellation()
        let worker = Task {
            try await service.validate(model: model)
            onUpdate(.model(model))
            onUpdate(.working)
            return try await service.stream(prompt: prompt, model: model, format: format) { onUpdate(.response($0)) }
        }
        request = worker
        defer { request = nil }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    func cancel() {
        request?.cancel()
    }
}

@MainActor
final class OllamaService {
    /// Only aggregate counters from local chat completion packets. A missing
    /// measurement makes that session total unavailable rather than a partial sum.
    struct Usage: Sendable, Encodable {
        private(set) var completions = 0
        private(set) var inputTokens: Int64? = 0
        private(set) var outputTokens: Int64? = 0
        private(set) var inferenceNanoseconds: Int64? = 0
        private(set) var totalNanoseconds: Int64? = 0

        fileprivate mutating func record(_ chunk: ChatChunk) {
            func sum(_ lhs: Int64?, _ rhs: Int64?) -> Int64? {
                guard let lhs, let rhs, lhs >= 0, rhs >= 0, rhs <= Int64.max - lhs else { return nil }
                return lhs + rhs
            }
            completions += 1
            inputTokens = sum(inputTokens, chunk.promptCount)
            outputTokens = sum(outputTokens, chunk.evalCount)
            inferenceNanoseconds = sum(inferenceNanoseconds, sum(chunk.promptDuration, chunk.evalDuration))
            totalNanoseconds = sum(totalNanoseconds, chunk.totalDuration)
        }
    }

    private(set) var usage = Usage()
    let port: UInt16
    private let endpoint: URL
    private let session: URLSession

    init(port: UInt16 = CoreConfig.defaultOllamaPort) {
        self.port = port
        self.endpoint = URL(string: "http://127.0.0.1:\(port)")!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0, "ProxyAutoConfigEnable": 0
        ]
        configuration.timeoutIntervalForResource = 300
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
    }

    var compatibleEndpoint: String {
        endpoint.appendingPathComponent("v1").absoluteString
    }

    func listModels() async throws -> [String] {
        var models = [String]()
        for entry in try await availableTags() {
            try Task.checkCancellation()
            if try await isLocalCompletionModel(entry.name) {
                models.append(entry.name)
            }
        }
        return models
    }

    func validate(model: String) async throws {
        guard try await availableTags().contains(where: { $0.name == model }),
              try await isLocalCompletionModel(model) else {
            throw LocalEngineError.modelUnavailable
        }
    }

    func stream(prompt: String, model: String, format: Data? = nil, onText: (String) -> Void) async throws -> String {
        let body = ChatRequest(model: model, messages: [.init(role: "user", content: prompt)])
        var request = URLRequest(url: endpoint.appendingPathComponent("api/chat"), timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoded = try JSONEncoder().encode(body)
        if let format {
            guard var fields = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
                throw LocalEngineError.invalidOllamaResponse
            }
            fields["format"] = try JSONSerialization.jsonObject(with: format)
            fields["options"] = ["temperature": 0, "num_predict": 4096]
            request.httpBody = try JSONSerialization.data(withJSONObject: fields)
        } else {
            request.httpBody = encoded
        }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            try ensureSuccess(response)
            var result = ""
            var completed = false
            for try await line in bytes.lines {
                try Task.checkCancellation()
                let chunk = try JSONDecoder().decode(ChatChunk.self, from: Data(line.utf8))
                guard chunk.error == nil, !chunk.isRemote else { throw LocalEngineError.invalidOllamaResponse }
                if let text = chunk.message?.content, !text.isEmpty {
                    result.append(text)
                    onText(result)
                }
                if chunk.done == true {
                    usage.record(chunk)
                    completed = true
                    break
                }
            }
            try Task.checkCancellation()
            guard completed else { throw LocalEngineError.invalidOllamaResponse }
            let finalText = result.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !finalText.isEmpty else { throw LocalEngineError.emptyResponse }
            return finalText
        } catch {
            throw translate(error)
        }
    }

    private func availableTags() async throws -> [ModelTag] {
        let response: ModelList = try await read("api/tags")
        var seen = Set<String>()
        return response.models
            .filter { !$0.isRemote && $0.size > 0 && Self.validModelName($0.name) && seen.insert($0.name).inserted }
            .sorted { ($0.size, $0.name) < ($1.size, $1.name) }
    }

    private func isLocalCompletionModel(_ name: String) async throws -> Bool {
        let details: ModelDetails = try await read("api/show", body: ["model": name])
        return !details.isRemote && details.capabilities.contains("completion")
    }

    private func read<Response: Decodable>(
        _ path: String,
        body: [String: String]? = nil
    ) async throws -> Response {
        var request = URLRequest(url: endpoint.appendingPathComponent(path), timeoutInterval: 8)
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        do {
            let (data, response) = try await session.data(for: request)
            try ensureSuccess(response)
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw translate(error)
        }
    }

    private func ensureSuccess(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw LocalEngineError.invalidOllamaResponse
        }
    }

    private func translate(_ error: any Error) -> any Error {
        if Task.isCancelled || error is CancellationError { return CancellationError() }
        if let error = error as? LocalEngineError { return error }
        if let error = error as? URLError {
            switch error.code {
            case .cancelled: return CancellationError()
            case .timedOut: return LocalEngineError.timedOut
            default: return LocalEngineError.ollamaUnavailable
            }
        }
        return LocalEngineError.invalidOllamaResponse
    }

    private static func validModelName(_ name: String) -> Bool {
        let pattern = #"^[A-Za-z0-9][A-Za-z0-9_.-]*(/[A-Za-z0-9][A-Za-z0-9_.-]*)*(:[A-Za-z0-9][A-Za-z0-9_.-]*)?$"#
        guard name.utf8.count <= 160, !name.lowercased().hasSuffix("-cloud") else { return false }
        return name.range(of: pattern, options: .regularExpression) == name.startIndex..<name.endIndex
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private protocol OllamaLocalResponse {
    var remoteModel: String? { get }
    var remoteHost: String? { get }
}

private extension OllamaLocalResponse {
    var isRemote: Bool {
        !(remoteModel ?? "").isEmpty || !(remoteHost ?? "").isEmpty
    }
}

private struct ModelList: Decodable {
    let models: [ModelTag]
}

private struct ModelTag: Decodable, OllamaLocalResponse {
    let name: String
    let size: Int64
    let remoteModel: String?
    let remoteHost: String?

    enum CodingKeys: String, CodingKey {
        case name, size
        case remoteModel = "remote_model"
        case remoteHost = "remote_host"
    }
}

private struct ModelDetails: Decodable, OllamaLocalResponse {
    let capabilities: [String]
    let remoteModel: String?
    let remoteHost: String?

    enum CodingKeys: String, CodingKey {
        case capabilities
        case remoteModel = "remote_model"
        case remoteHost = "remote_host"
    }
}

private struct ChatRequest: Encodable {
    struct Message: Encodable {
        let role: String
        let content: String
    }

    let model: String
    let messages: [Message]
    let stream = true
    let think = false
}

private struct ChatChunk: Decodable, OllamaLocalResponse {
    struct Message: Decodable { let content: String? }
    let message: Message?
    let done: Bool?
    let error: String?
    let remoteModel: String?
    let remoteHost: String?
    let promptCount: Int64?
    let evalCount: Int64?
    let promptDuration: Int64?
    let evalDuration: Int64?
    let totalDuration: Int64?

    enum CodingKeys: String, CodingKey {
        case message, done, error
        case promptCount = "prompt_eval_count"
        case evalCount = "eval_count"
        case promptDuration = "prompt_eval_duration"
        case evalDuration = "eval_duration"
        case totalDuration = "total_duration"
        case remoteModel = "remote_model"
        case remoteHost = "remote_host"
    }
}
