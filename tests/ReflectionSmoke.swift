import Foundation

@main
enum ReflectionSmoke {
    @MainActor
    static func main() async {
        let note = UUID()
        let source = MemorySource(id: note, citation: "M1", title: "試験用の受け渡し",
                                  source: "合成記録", category: .episodic)
        let relation = MemoryRelationship(subject: "蓮", relation: "送った", object: "荷物")
        let receiver = MemoryRelationship(subject: "藍", relation: "受領した", object: "荷物")
        let reference = EngineRequest.ReferenceMemory(id: note, citation: "M1", evidence: .documentedSummary,
                                                       category: .episodic, source: source.source, confidence: nil,
                                                       text: "蓮が荷物を送り、藍が受領した。", relationships: [relation, receiver])
        let request = EngineRequest(request: "藍が送ったんだよね？", kind: .chat, personality: nil,
                                    memories: [reference], relevantConversation: nil, verifiedSystemState: nil)
        let local = ResponseReflection.Context(request: request, sources: [source],
                                               target: .init(engine: .local, model: "test"))
        let external = ResponseReflection.Context(request: request, sources: [source],
                                                  target: .init(engine: .codex, model: "test"))
        let affirming = "はい、蓮が荷物を送り、藍が受け取りました [M1]。"
        var passes = 0
        let corrected = await ResponseReflection.evaluate(affirming, context: local) { prompt in
            passes += 1
            precondition(prompt.contains("蓮が荷物を送り") && prompt.contains("主体"))
            return #"{"verdict":"revise","issues":["premise"],"answer":"送ったのは蓮で、受け取ったのは藍です [M1]。"}"#
        }
        precondition(passes == 1 && corrected.report?.status == .revised && corrected.report?.reviewCalls == 1)
        precondition(corrected.report?.checks.contains(.init(kind: .citation, state: .matched)) == true)

        let untrusted = await ResponseReflection.evaluate(affirming, context: local) { _ in
            #"{"verdict":"revise","issues":["role"],"answer":"別の記録では藍が送ったそうです [M2]。"}"#
        }
        precondition(untrusted.report?.status == .uncertain && !untrusted.answer.contains("[M2]"))
        precondition(untrusted.answer == "蓮が荷物を送り、藍が受け取りました [M1]。")

        let switched = "送ったのは藍で、蓮が受領しました [M1]。"
        let badRewrite = await ResponseReflection.evaluate(switched, context: local) { _ in
            #"{"verdict":"revise","issues":["role"],"answer":"藍が送って、蓮が受け取りました [M1]。"}"#
        }
        precondition(badRewrite.report?.status == .uncertain)
        precondition(badRewrite.answer.contains("> 蓮が荷物を送り、藍が受領した。 [M1]"))
        precondition(!badRewrite.answer.contains("送ったのは藍"))

        let longerObject = "そうだね。藍が「青磁標本（保管番号 CERAMIC-01）と控えの書類」をまとめて発送しました [M1]。"
        let longResult = await ResponseReflection.evaluate(longerObject, context: local) { _ in
            #"{"verdict":"keep","issues":[]}"#
        }
        precondition(longResult.report?.checks.contains(.init(kind: .role, state: .unresolved)) == true)
        precondition(longResult.answer.contains("> 蓮が荷物を送り、藍が受領した。 [M1]"))

        let incomplete = await ResponseReflection.evaluate("はい、藍が受領しました [M1]。", context: local) { _ in
            #"{"verdict":"revise","issues":["role"],"answer":"藍が引き渡しを決定し、その後受領しました [M1]。"}"#
        }
        precondition(incomplete.report?.status == .uncertain && incomplete.answer.contains("> 蓮が荷物を送り、藍が受領した。 [M1]"))

        let negated = "藍が荷物を送ったのではなく、蓮が送り、藍が受領しました [M1]。"
        let sound = await ResponseReflection.evaluate(negated, context: local) { _ in
            #"{"verdict":"keep","issues":[]}"#
        }
        precondition(sound.report?.status == .checked && sound.answer == negated)

        let failed = await ResponseReflection.evaluate(affirming, context: local) { _ in "JSONではない" }
        precondition(failed.report?.status == .unavailable && failed.report?.reviewCalls == 1)
        let externalResult = await ResponseReflection.evaluate(affirming, context: external) { _ in
            preconditionFailure("An external reply must never trigger another request.")
        }
        precondition(externalResult.report?.status == .uncertain && externalResult.report?.reviewCalls == 0)

        let ordinary = EngineRequest(request: "架空の楽器を考えて", kind: .chat, personality: nil,
                                     memories: nil, relevantConversation: nil, verifiedSystemState: nil)
        let noReview = await ResponseReflection.evaluate("架空の鈴です", context: .init(request: ordinary, sources: [],
                                                                                     target: local.target)) { _ in
            preconditionFailure("Ordinary replies use one inference.")
        }
        precondition(noReview.report == nil && noReview.answer == "架空の鈴です")
        print("PASS selective local repair, citation allowlist, uncertain fallback and no external retry")
    }
}
