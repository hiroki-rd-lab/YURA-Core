import Foundation
import NaturalLanguage

enum MemoryContext {
    struct Plan {
        var request: EngineRequest
        var trace: MemorySearchTrace
        var sources: [MemorySource]
        var choices: [MemoryNote]
        var payload: String?
    }

    static func request(_ prompt: String, kind: RequestKind, data: LocalData,
                        includePersonality: Bool, includeMemory: Bool, includeHistory: Bool,
                        selfModel: SelfModel? = nil, target: EngineTarget? = nil) -> EngineRequest {
        plan(prompt, kind: kind, data: data, includePersonality: includePersonality, includeMemory: includeMemory,
             includeHistory: includeHistory, selfModel: selfModel, target: target).request
    }

    static func plan(_ prompt: String, kind: RequestKind, data: LocalData,
                     includePersonality: Bool, includeMemory: Bool, includeHistory: Bool,
                     selfModel: SelfModel? = nil, target: EngineTarget? = nil,
                     oneTimeMemoryIDs: Set<UUID> = []) -> Plan {
        let aboutYura = SelfModel.isRelevant(to: prompt)
        let query = terms(prompt)
        let selected = target ?? selfModel.flatMap { state in
            guard let engine = state.engine, let model = state.model else { return nil }
            return EngineTarget(engine: engine, model: model)
        }
        let isExternal = selected?.engine.external == true
        let transferred = data.transferredCoreActive && (includePersonality || !isExternal)
        let budget = Budget(target: selected)
        let notes = data.memories.filter { ($0.transfer?.kind ?? .note) == .note }
        let search = MemorySearch.rank(notes, query: prompt)
        let memoryRelevant = !aboutYura || search.isRecall || (!isExternal && prompt.range(of: #"記憶を参照して|記憶の出典(?:も|を)(?:示し|教え)"#, options: .regularExpression) != nil)
        func requiresOneTimeChoice(_ note: MemoryNote) -> Bool {
            isExternal && (!includeMemory || note.transfer?.externalAllowed == false)
        }
        let choices = search.candidates.filter { memoryRelevant && $0.eligible &&
            $0.evidenceExclusion == nil && requiresOneTimeChoice($0.note) }
            .prefix(8).map(\.note)
        let allowedSelection = oneTimeMemoryIDs.intersection(choices.map(\.id))
        // Explicit selections get the same budget as automatic matches, but are considered first.
        let ordered = search.candidates.filter { allowedSelection.contains($0.note.id) } +
            search.candidates.filter { !allowedSelection.contains($0.note.id) }
        var available = budget.characters
        var sources: [MemorySource] = []
        var references: [EngineRequest.ReferenceMemory] = []
        var decisions: [UUID: MemorySearchTrace.Candidate] = [:]
        var denied = false
        var matched = false
        var insufficientEvidence = false
        var request = EngineRequest(
            request: prompt,
            kind: kind,
            personality: includePersonality && !transferred ? data.personality : nil,
            memories: nil,
            relevantConversation: nil,
            verifiedSystemState: aboutYura ? selfModel : nil
        )
        if transferred { request.identityCore = String(data.personality.prefix(2_000)) }

        for candidate in ordered {
            let note = candidate.note
            let title = note.transfer?.title ?? String(note.text.prefix(42))
            var decision = MemorySearchTrace.Candidate(id: note.id, title: title, category: note.category,
                                                      score: candidate.score, reason: candidate.reasons.joined(separator: "・"),
                                                      source: note.source, confidence: note.confidence)
            let manuallySelected = allowedSelection.contains(note.id)
            if !memoryRelevant {
                decision.reason = "実行状態の質問のため記憶の添付を省略"
            } else if !candidate.eligible {
                decision.reason = "関連性の基準未満" + (decision.reason.isEmpty ? "" : "（" + decision.reason + "）")
            } else if let explanation = candidate.evidenceExclusion {
                decision.reason = explanation
                insufficientEvidence = true
            } else {
                matched = true
                if !manuallySelected && !includeMemory {
                    decision.reason = "依頼の記憶添付がオフ"
                    if isExternal && note.transfer?.externalAllowed == false {
                        decision.reason += "・外部送信の個別許可なし"
                    }
                    denied = true
                } else if !manuallySelected && requiresOneTimeChoice(note) {
                    decision.reason = "外部送信の個別許可なし"
                    denied = true
                } else if references.count >= budget.notes {
                    decision.reason = "記憶の添付件数の上限"
                } else if var excerpt = reference(note, limit: budget.note, remaining: &available) {
                    let citation = "M\(sources.count + 1)"
                    excerpt.id = note.id
                    excerpt.citation = citation
                    if let relations = note.relationships, !relations.isEmpty {
                        let length = relations.reduce(0) { $0 + $1.subject.count + $1.relation.count + $1.object.count + ($1.event?.count ?? 0) }
                        if length <= available {
                            excerpt.relationships = relations
                            available -= length
                        }
                    }
                    sources.append(.init(id: note.id, citation: citation, title: title,
                                         source: excerpt.source, category: note.category))
                    references.append(excerpt)
                    decision.selected = true
                    let reason = manuallySelected ? "今回の送信候補に選択" : "関連する記憶として採用"
                    decision.reason = reason + (decision.reason.isEmpty ? "" : "（" + decision.reason + "）")
                } else {
                    decision.reason = "追加文脈の文字数の上限"
                }
            }
            decisions[note.id] = decision
        }
        let profiles = references.filter { $0.category == .profile }
        let general = references.filter { $0.category != .profile }
        request.userModel = profiles.isEmpty ? nil : profiles
        request.memories = general.isEmpty ? nil : general
        if search.isRecall {
            if !references.isEmpty {
                request.memoryAvailability = denied ? "partiallyAttached" : "attached"
            } else if denied {
                request.memoryAvailability = isExternal ? "withheldByConsent" : "attachmentDisabled"
            } else if insufficientEvidence {
                request.memoryAvailability = "insufficientEvidence"
            } else {
                request.memoryAvailability = matched ? "outsideContextBudget" : "noRelevantMemory"
            }
        }

        if includeHistory && !aboutYura && !search.isRecall {
            let turns = relevantTurns(data.tasks, prompt: prompt, kind: kind, query: query,
                                      external: isExternal, hasTransfer: data.hasIdentityTransfer).suffix(budget.turns)
            var excerpts: [EngineRequest.PreviousTurn] = []
            for turn in turns {
                guard let user = take(turn.user.text, limit: 420, remaining: &available) else { break }
                let assistant = turn.assistant.flatMap { take($0.text, limit: budget.note, remaining: &available) }
                excerpts.append(.init(user: .init(evidence: turn.user.evidence, text: user),
                                      assistant: assistant.map { .init(evidence: .unverifiedAssistantOutput, text: $0) }))
            }
            request.relevantConversation = excerpts.isEmpty ? nil : excerpts
        }
        if transferred && !aboutYura && !search.isRecall {
            let entries = data.memories.filter { !isExternal || $0.transfer?.externalAllowed == true }
            let extended = relevantNotes(entries.filter { $0.transfer?.kind == .extended }, prompt: prompt, query: query)
                .prefix(budget.extended).compactMap { reference($0, limit: budget.note, remaining: &available) }
            let examples = relevantNotes(entries.filter { $0.transfer?.kind == .example }, prompt: prompt, query: query)
                .prefix(1).compactMap { reference($0, limit: budget.example, remaining: &available) }
            request.identityExtended = extended.isEmpty ? nil : extended
            request.dialogueExamples = examples.isEmpty ? nil : examples
        }
        if aboutYura && selfModel != nil {
            request.currentRequestContext = .init(includedSavedNotes: sources.count, includedPriorTurns: request.relevantConversation?.count ?? 0)
        }
        var trace = MemorySearchTrace(query: prompt, queryTerms: search.terms, searchedCount: notes.count,
                                      candidates: search.candidates.compactMap { decisions[$0.note.id] },
                                      includedIds: sources.map(\.id), approvalState: isExternal ? "pending" : "local",
                                      memoryAvailability: request.memoryAvailability)
        let payload = try? request.prompt()
        if let payload { trace.measure(payload) }
        return .init(request: request, trace: trace, sources: sources, choices: choices, payload: payload)
    }

    private struct Budget {
        var characters: Int
        var note: Int
        var notes: Int
        var turns: Int
        var extended: Int
        var example: Int

        init(target: EngineTarget?) {
            if target?.engine == .codex {
                (characters, note, notes, turns, extended, example) = (6_000, 850, 7, 3, 2, 900)
            } else if target?.model.contains(":9b") == true {
                (characters, note, notes, turns, extended, example) = (3_600, 650, 5, 2, 2, 620)
            } else {
                (characters, note, notes, turns, extended, example) = (2_200, 450, 4, 2, 1, 430)
            }
        }
    }

    private static func take(_ text: String, limit: Int, remaining: inout Int) -> String? {
        guard remaining > 0, !text.isEmpty else { return nil }
        let piece = String(text.prefix(min(remaining, limit)))
        remaining -= piece.count
        return piece
    }

    private static func reference(_ note: MemoryNote, limit: Int, remaining: inout Int) -> EngineRequest.ReferenceMemory? {
        guard let excerpt = take(note.groundingExcerpt ?? note.text, limit: limit, remaining: &remaining) else { return nil }
        let metadata = note.transfer
        let edited = metadata?.editedFromSource == true
        let originalEvidence = metadata.flatMap { EngineRequest.Evidence(rawValue: $0.evidence.rawValue) }
        let label: EngineRequest.Evidence = edited && originalEvidence == .userStatement ? .savedNote : originalEvidence ?? .savedNote
        let source = (edited ? "編集済み資料・" : "") + note.source
        return .init(evidence: label, category: note.category, source: String(source.prefix(120)),
                     confidence: note.confidence, title: metadata?.title, documentDate: metadata?.documentDate,
                     occurredAt: metadata?.occurredAt, text: excerpt)
    }

    static func localSummary(_ tasks: [YuraTask]) -> String? {
        let recent = tasks.filter { $0.status == .completed }.suffix(10)
        let lines = recent.map { task in
            "・利用者「\(digest(task.prompt, limit: 66))」／AIの過去の応答（未検証）「\(digest(task.response, limit: 100))」"
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func relevantNotes(_ notes: [MemoryNote], prompt: String, query: Set<String>) -> [MemoryNote] {
        let profile = matches(#"(?i)(?:私|僕|俺|自分|利用者|ユーザー)(?:自身)?(?:の|が|について).{0,24}(?:好み|嗜好|プロフィール|関心|興味|創作|知って)|my\s+(?:preferences|profile|interests|creative work)"#, in: prompt)
        let projects = profile && matches(#"(創作活動|制作活動|プロジェクト|作品|これまでに.+作)"#, in: prompt)
        let recall = matches(#"(以前|これまで|過去の|思い出|始まった|きっかけ|由来|名前の)"#, in: prompt)
        let clock = Double(localTimestamp())
        let ranked = notes.enumerated().compactMap { item -> (note: MemoryNote, score: Double, index: Int)? in
            let note = item.element
            let matching: Double
            if let metadata = note.transfer {
                let labels = ([metadata.title] + metadata.tags).joined(separator: " ")
                let labelScore = relevance(labels, query: query)
                let textScore = relevance(note.text, query: query)
                let named = metadata.title
                    .components(separatedBy: CharacterSet(charactersIn: "（()）・"))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .contains { $0.count >= 4 && normalized(prompt).contains(normalized($0)) }
                switch metadata.kind {
                case .extended, .example:
                    matching = labelScore
                case .note:
                    switch note.category {
                    case .profile:
                        guard profile else { return nil }
                        matching = max(0.5, labelScore + textScore)
                    case .project:
                        guard named || projects else { return nil }
                        matching = named ? 20 + labelScore : max(0.5, labelScore)
                    case .episodic:
                        guard named || recall else { return nil }
                        matching = named ? 15 + labelScore : labelScore
                    default:
                        matching = labelScore
                    }
                }
            } else {
                matching = relevance(note.text, query: query)
            }
            guard matching > 0 else { return nil }
            let ageInDays = max(0, clock - Double(note.updatedAt)) / 86_400_000
            let recency = note.updatedAt > 0 ? 0.1 / (1 + ageInDays / 30) : 0
            let authority = note.transfer?.evidence == .userStatement && note.transfer?.editedFromSource != true ? 0.15 : 0
            return (note, matching + (note.confidence ?? 0) * 0.2 + (note.transfer?.importance ?? 0) * 0.5 + authority + recency, item.offset)
        }.sorted { first, second in
            first.score == second.score ? first.index > second.index : first.score > second.score
        }
        return ranked.map(\.note)
    }

    private static func matches(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func relevantTurns(_ tasks: [YuraTask], prompt: String, kind: RequestKind, query: Set<String>,
                                      external: Bool, hasTransfer: Bool) -> [EngineRequest.PreviousTurn] {
        guard prompt.range(of: #"(?i)^\s*(別の話|話は変わ|話を変え|話変わ|別件|別の質問|ところで|それとは別|new topic|unrelated question)"#,
                           options: .regularExpression) == nil else { return [] }
        let finished = tasks.filter { $0.status == .completed }
        let followUp = prompt.range(of: #"(?i)(さっき|先ほど|直前|前回の|前の(?:質問|話|案|依頼|件|表|回答)|続き|^\s*(?:それ(?:は|を|の|について)|その(?:話|案|理由|例)|この案|もう少し)|as above|previous (?:answer|request)|follow up)"#,
                                    options: .regularExpression) != nil
        let ranked = finished.enumerated().compactMap { item -> (index: Int, score: Double)? in
            let score = relevance(item.element.prompt, query: query)
            return score > 0 ? (item.offset, score) : nil
        }.sorted { first, second in
            first.score == second.score ? first.index > second.index : first.score > second.score
        }
        var selected = Array(ranked.prefix(followUp ? 2 : 3).map(\.index))
        if followUp, let recent = finished.lastIndex(where: { $0.kind == kind }), !selected.contains(recent) {
            selected.append(recent)
        }
        return selected.sorted().map { index in
            let task = finished[index]
            let excerpt = String(task.response.prefix(750))
            let privateReply = task.localTransferHistory ?? (!task.engine.external && hasTransfer)
            let showReply = !(external && privateReply) && (followUp || relevance(excerpt, query: query) > 0)
            let assistant = showReply ? excerpt : nil
            return EngineRequest.PreviousTurn(
                user: .init(evidence: .userStatementOrQuestion, text: String(task.prompt.prefix(420))),
                assistant: assistant.map { .init(evidence: .unverifiedAssistantOutput, text: $0) }
            )
        }
    }

    private static func digest(_ text: String, limit: Int) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && !$0.hasPrefix("```") } ?? text
        let sentence = line.split(separator: "。", maxSplits: 1).first.map(String.init) ?? line
        return String(sentence.prefix(limit)) + (sentence.count > limit ? "…" : "")
    }

    private static let stopWords: Set<String> = [
        "これ", "それ", "あれ", "もの", "こと", "です", "ます", "した", "する", "して", "ください",
        "ある", "いる", "について", "よう", "だけ", "教え", "あなた", "今回", "前回", "話題",
        "質問", "考え", "考える", "答え", "説明", "できる", "必要", "意味", "どう", "なぜ", "架空", "人間", "存在", "情報", "実際", "ユーザー", "利用者", "what",
        "with", "please", "from", "yura", "about", "could", "would", "should", "explain", "answer"
    ]

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func terms(_ text: String) -> Set<String> {
        let text = normalized(text)
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var terms = Set<String>()
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let word = String(text[range])
            if word.count >= 2, !stopWords.contains(word),
               word.contains(where: { $0.isLetter }) {
                terms.insert(word)
            }
            return terms.count < 48
        }
        return terms
    }

    private static func relevance(_ text: String, query: Set<String>) -> Double {
        guard !query.isEmpty else { return 0 }
        let found = terms(text).intersection(query)
        guard found.count >= 2 || found.contains(where: { $0.count >= 4 }) else { return 0 }
        return found.reduce(0) { $0 + Double(min($1.count, 8)) }
    }
}
