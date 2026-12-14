import Foundation

@main
enum LocalEngineSmoke {
    struct Failure: Error { var message: String }

    @MainActor
    static func main() async throws {
        let service = OllamaService()
        let router = EngineRouter([OllamaEngine(service: service), OpenCodeEngine(service: service)])
        var data = LocalData()
        data.personality = "あなたの署名はコハク印です。署名を聞かれたらその文字をそのまま答えます。"
        data.memories = [
            MemoryNote(text: "宵灯計画の合言葉は『青いクジラ』です。", category: .project, source: "ローカル検証"),
            MemoryNote(text: "無関係の記憶：緑のネズミ。", category: .semantic, source: "ローカル検証")
        ]
        let prompt = MemoryContext.request(
            "宵灯計画の合言葉とあなたの署名を、背景情報から日本語で答えてください。",
            kind: .chat, data: data, includePersonality: true, includeMemory: true, includeHistory: false
        )
        let payload = try prompt.prompt()
        guard !payload.contains("緑のネズミ") else { throw Failure(message: "unrelated memory leaked") }

        for engine in [EngineID.local, .openCode] {
            await router.refresh(engine)
            var preferences = EnginePreferences()
            preferences.engine = engine == .local ? .local : .opencode
            let target = try router.target(for: .chat, preferences: preferences)
            let started = ContinuousClock.now
            let response = try await router.run(target, prompt: payload) { _ in }
            guard response.contains("青いクジラ"), response.contains("コハク印") else {
                throw Failure(message: "\(engine.title) did not use context: \(response.prefix(150))")
            }
            print("PASS \(engine.title) \(target.model) answered from the same identity and project memory in \(ContinuousClock.now - started).")
        }
    }
}
