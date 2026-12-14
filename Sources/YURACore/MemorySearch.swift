import Foundation
import NaturalLanguage

enum MemorySearch {
    struct Candidate {
        var note: MemoryNote
        var score: Double
        var eligible: Bool
        var reasons: [String]
        var evidenceExclusion: String? = nil
    }

    struct Result {
        var terms: [String]
        var isRecall: Bool
        var candidates: [Candidate]
    }

    static func rank(_ notes: [MemoryNote], query: String) -> Result {
        var query = Query(query)
        let documents = notes.map(Document.init)
        if query.origin {
            query.namedProjects = Set(documents.filter { $0.note.category == .project }
                .flatMap(\.titleAliases).filter { $0.count >= 4 && query.compact.contains($0) })
        }
        let clock = Double(localTimestamp())
        let candidates = documents.enumerated().map { position, document in
            (position, score(document, query: query, clock: clock))
        }.sorted { first, second in
            if first.1.eligible != second.1.eligible { return first.1.eligible }
            if first.1.score != second.1.score { return first.1.score > second.1.score }
            return first.0 > second.0
        }.map { $0.1 }
        return Result(terms: query.displayTerms, isRecall: query.recall, candidates: candidates)
    }

    private struct Query {
        var compact: String
        var words: Set<String>
        var otherNamedSubject: Bool
        var asksNameOrigin: Bool
        var origin: Bool
        var recall: Bool
        var asksProfile: Bool
        var broadProfile: Bool
        var asksPortfolio: Bool
        var asksProcedure: Bool
        var asksAboutAbsence: Bool
        var asksCreationMotive: Bool
        var namedProjects: Set<String> = []

        init(_ input: String) {
            let raw = folded(input)
            compact = searchable(input)
            words = wordSet(input)
            let namesAssistant = hasAssistantName(raw)
            otherNamedSubject = matches(#"(?:assistant|アシスタント)(?:以外|とは別|と呼ばれる(?:人物|人|生物|作品|企業|店))"#, raw)
            let personal = matches(#"(?:私|僕|俺|わたし|ぼく|おれ|自分|利用者|ユーザー)(?:自身)?(?:の|が|は|について)|\b(?:me|my)\b"#, raw)
            origin = matches(originPattern, raw)
            asksCreationMotive = matches(#"制作(?:開始の|を始めた|の)?(?:理由|動機|きっかけ)|(?:作|造)(?:り始めた|り出した|っている|ってる|った|る)(?:理由|動機|きっかけ)|開発(?:を始めた|の)(?:理由|動機|きっかけ)"#, raw)
            let naming = matches(namingPattern, raw)
            let recollection = matches(#"覚えて|思い出|過去の|以前|これまで|何だった|だったっけ|やったっけ|やっけ|だっけ|記録に|記憶に|\brecall\b"#, raw)
            let call = namesAssistant && matches(#"呼ん|呼ぶ|呼ば|\bcalled\b"#, raw)
            let addressedAssistant = matches(#"(?:この|今の|いまの|現在の)(?:アシスタント|相棒|ai)|あなた(?:自身)?の|\b(?:this assistant|your)\b"#, raw)
            let presentName = matches(#"^\s*(?:(?:今|いま|現在)の)?(?:呼び名|呼称|名前|名称)(?:[はがの、,]|$)|現在使って(?:る|いる).{0,5}(?:呼び名|呼称|名前|名称)"#, raw)
            let implicitName = !personal && (matches(#"名乗|最初.{0,8}(?:呼び名|名前|名称)"#, raw) || naming && (addressedAssistant || presentName))
            let decision = matches(#"(?:誰|どちら|どっち).{0,10}(?:提案|出し|考え|決め)|提案|決ま|決め|\b(?:propose|decid)\w*\b"#, raw)
            asksNameOrigin = !otherNamedSubject && (namesAssistant && (naming || call) || implicitName && (origin || recollection || decision))
            broadProfile = matches(#"(?:私|僕|俺|わたし|ぼく|おれ|利用者|ユーザー)(?:自身)?について.{0,25}(?:知って|どんな|情報|覚えて)|(?:私|僕|俺|利用者|ユーザー)のプロフィール|\bmy profile\b"#, raw)
            asksProfile = broadProfile || personal && matches(profilePattern, raw)
            asksPortfolio = personal && matches(#"創作活動|制作活動|(?:私|僕|俺|自分|利用者|ユーザー)の(?:作品|プロジェクト|創作|制作)|これまで.{0,14}(?:作|創)|\bmy (?:projects|creative work)\b"#, raw)
            asksProcedure = matches(#"手順|手続|やり方|進め方|方法|工程|段取り|進めるには|どう(?:進|作)|\b(?:procedure|workflow)\b"#, raw)
            let asksSavedKnowledge = matches(#"(?:記憶|覚えている内容|記録)(?:が|に|を).{0,16}(?:ない|無い|ある|残って|探し|確認)|\b(?:find|look up).{0,16}(?:memory|record)\b"#, raw)
            asksAboutAbsence = matches(#"(?:記憶|記録|情報)(?:が|は|に).{0,12}(?:ない|無い)(?:場合|とき|なら|時)"#, raw)
            recall = !asksAboutAbsence && (recollection || asksNameOrigin || asksProfile || asksPortfolio || asksSavedKnowledge || origin && personal)
        }

        var displayTerms: [String] {
            words.sorted() + (asksNameOrigin ? ["命名・呼び名の経緯"] : []) +
                (asksProfile ? ["本人の関心・嗜好"] : []) + (origin ? ["由来・動機"] : [])
        }
    }

    private struct Document {
        var note: MemoryNote
        var mainTitle: String
        var titleAliases: [String]
        var tags: [String]
        var titleWords: Set<String>
        var bodyWords: Set<String>
        var relationshipWords: Set<String>
        var namesAssistant: Bool
        var naming: Bool
        var origin: Bool
        var labeledOrigin: Bool

        init(_ note: MemoryNote) {
            self.note = note
            let title = note.transfer?.title ?? ""
            let originalTags = note.transfer?.tags ?? []
            mainTitle = searchable(title)
            titleAliases = title.components(separatedBy: CharacterSet(charactersIn: "（()）・／/"))
                .map(searchable).filter(Self.usefulPhrase)
            tags = originalTags.map(searchable).filter(Self.usefulPhrase)
            let labels = ([title] + originalTags).joined(separator: " ")
            titleWords = wordSet(labels)
            bodyWords = wordSet(note.text)
            let relationships = note.relationships?.map { "\($0.subject) \($0.relation) \($0.object) \($0.event ?? "")" }.joined(separator: " ") ?? ""
            relationshipWords = wordSet(relationships)
            let eventLabels = folded(labels + " " + relationships)
            let eventText = folded(note.text)
            namesAssistant = hasAssistantName(eventLabels) || hasAssistantName(eventText)
            naming = matches(namingPattern, eventLabels) || matches(namingPattern, eventText)
            origin = matches(originPattern, eventLabels) || matches(originPattern, eventText)
            labeledOrigin = matches(originPattern, eventLabels)
        }

        private static func usefulPhrase(_ text: String) -> Bool {
            text.count >= 3 && !stopWords.contains(text) && text != "yura"
        }
    }

    private static func score(_ document: Document, query: Query, clock: Double) -> Candidate {
        let note = document.note
        let kind = note.transfer?.kind ?? .note
        let titled = !document.mainTitle.isEmpty && document.mainTitle.count >= 4 && query.compact.contains(document.mainTitle)
        let titleAliases = document.titleAliases.filter { $0.count >= 4 && query.compact.contains($0) }
        let matchedTags = document.tags.filter { $0.count >= 4 && query.compact.contains($0) }
        let labelHits = query.words.intersection(document.titleWords)
        let relationHits = query.words.intersection(document.relationshipWords).subtracting(labelHits)
        let bodyHits = query.words.intersection(document.bodyWords).subtracting(labelHits).subtracting(relationHits)
        let labelPoints = points(labelHits)
        let relationPoints = points(relationHits)
        let bodyPoints = points(bodyHits)
        let exact = titled || !titleAliases.isEmpty
        let strongLabel = exact || !matchedTags.isEmpty || labelHits.count >= 2 || labelHits.contains(where: isDistinctive)
        let strongBody = bodyHits.count >= 2 || bodyHits.contains(where: isDistinctive)
        let strongRelationship = relationHits.count >= 2 || relationHits.contains(where: isDistinctive)
        let nameOrigin = query.asksNameOrigin && document.naming && document.namesAssistant && kind == .note
        let bodyEligible = strongBody || strongRelationship
        let showsNamedProject = query.namedProjects.isEmpty || mentionsProject(document, named: query.namedProjects)
        var value = (exact ? 10.0 : 0) + Double(min(matchedTags.count, 3)) * 2.7 +
            labelPoints * 1.55 + relationPoints * 1.45 + bodyPoints * 0.95
        var reasons: [String] = []
        if exact { reasons.append("表題または別名が一致") }
        if !matchedTags.isEmpty { reasons.append("一致したタグ「\(matchedTags.sorted().joined(separator: "、"))」") }
        if !labelHits.isEmpty { reasons.append("表題・タグで一致した語「\(labelHits.sorted().joined(separator: "、"))」") }
        if !relationHits.isEmpty { reasons.append("主体・関係・対象で一致した語「\(relationHits.sorted().joined(separator: "、"))」") }
        if !bodyHits.isEmpty { reasons.append("本文で一致した語「\(bodyHits.sorted().joined(separator: "、"))」") }

        let eligible: Bool
        if query.asksAboutAbsence {
            eligible = false
        } else if kind != .note {
            eligible = strongLabel && !query.asksNameOrigin && query.namedProjects.isEmpty && !query.asksPortfolio
        } else {
            switch note.category {
            case .episodic:
                if nameOrigin {
                    value += 17
                    reasons.append("命名・呼び名についての質問と、記録の対象・出来事が一致")
                }
                let namesProjectInLabels = query.namedProjects.isEmpty ||
                    !query.namedProjects.isDisjoint(with: document.titleAliases + document.tags)
                eligible = !query.otherNamedSubject && (nameOrigin || namesProjectInLabels && !query.asksNameOrigin &&
                    (exact || query.recall && (strongLabel || bodyEligible)))
            case .project:
                if query.origin && document.origin && (exact || bodyEligible) {
                    value += 3
                    reasons.append("質問と記憶に由来・制作開始の観点がある")
                }
                if query.origin && showsNamedProject && document.labeledOrigin && note.transfer?.evidence == .userStatement {
                    value += 12
                    reasons.append("制作の経緯について本人が確認した記憶")
                }
                if query.asksPortfolio && value == 0 { value = 1 }
                eligible = !query.asksNameOrigin && showsNamedProject &&
                    (exact || query.asksPortfolio || query.origin && (strongLabel || bodyEligible) ||
                     note.transfer == nil && bodyEligible)
            case .profile:
                if query.broadProfile && value == 0 { value = 1 }
                if query.asksProfile && value > 0 {
                    value += 2
                    reasons.append("本人の関心・傾向についての質問")
                }
                eligible = query.asksProfile && !query.asksNameOrigin && (query.broadProfile || strongLabel || bodyEligible || !labelHits.isEmpty)
            case .procedural:
                eligible = !query.asksNameOrigin && showsNamedProject && (strongLabel || query.asksProcedure && bodyEligible)
            case .identity, .semantic, .working:
                eligible = !query.asksNameOrigin && showsNamedProject && (strongLabel || bodyEligible)
            }
        }
        if eligible {
            let importance = (note.transfer?.importance ?? 0) * 0.6
            let confidence = (note.confidence ?? 0) * 0.35
            let authority = note.transfer?.evidence == .userStatement && note.transfer?.editedFromSource != true ? 0.2 : 0
            let ageInDays = max(0, clock - Double(note.updatedAt)) / 86_400_000
            let recency = note.updatedAt > 0 ? 0.12 / (1 + ageInDays / 30) : 0
            value += importance + confidence + authority + recency
            if importance + confidence + authority + recency > 0 { reasons.append("重要度・確度・出典・更新日時を順位に反映") }
        } else {
            reasons.append(value > 0 ? "対象・記憶分類・関連性の条件を満たさない" : "一致する対象・語がない")
        }
        let lacksMotive = eligible && query.asksCreationMotive && !query.namedProjects.isEmpty &&
            note.category == .project && !document.labeledOrigin &&
            (note.transfer != nil || !matches(#"作(?:ろうと思った|り始めた)理由|制作動機|始めたきっかけ"#, folded(note.text)))
        return Candidate(note: note, score: (value * 100).rounded() / 100, eligible: eligible, reasons: reasons,
                         evidenceExclusion: lacksMotive ? "制作の記録に、制作開始の理由を示す出典がない" : nil)
    }

    private static func mentionsProject(_ document: Document, named: Set<String>) -> Bool {
        if !named.isDisjoint(with: document.titleAliases + document.tags) { return true }
        let text = searchable(document.note.text)
        return named.contains(where: text.contains)
    }

    private static func points(_ words: Set<String>) -> Double {
        words.sorted().reduce(0) { $0 + (isDistinctive($1) ? 2 : 1) }
    }

    private static func isDistinctive(_ term: String) -> Bool {
        (term.count >= 4 || term.count == 3 && term.unicodeScalars.allSatisfy(\.isASCII)) && !genericLongWords.contains(term)
    }

    private static func wordSet(_ value: String) -> Set<String> {
        let text = folded(value)
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var words: Set<String> = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let word = searchable(String(text[range]))
            if word.count >= 2, !stopWords.contains(word), word.first?.isLetter == true { words.insert(word) }
            return words.count < 256
        }
        return words
    }

    private static let japanese = Locale(identifier: "ja_JP")

    private static func folded(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .widthInsensitive], locale: japanese)
    }

    private static func searchable(_ value: String) -> String {
        let text = folded(value)
        return (text.applyingTransform(.hiraganaToKatakana, reverse: true) ?? text)
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func hasAssistantName(_ text: String) -> Bool {
        matches(#"(?<![a-z0-9])yura(?:\s+core)?(?![a-z0-9])|(?<![a-z0-9])assistant(?![a-z0-9])|アシスタント"#, text)
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static let namingPattern = #"名前|名称|命名|名(?:付|づ|乗)|呼び名|呼称|愛称|通称|ニックネーム|ネーミング|あだ名|\b(?:name|named|naming)\b"#
    private static let originPattern = #"経緯|由来|きっかけ|始め(?:た|る)|始ま|作り(?:出|だ)し|制作(?:動機|の理由)|動機|理由|最初|いきさつ|発端|そもそも|どういう流れ|どんな流れ|\b(?:origin|motive|started)\b"#
    private static let profilePattern = #"好み|嗜好|好き|興味|関心|惹か|ひかれ|魅力|プロフィール|好奇心|注目|\b(?:preferences|interests|profile|fascinates)\b"#
    private static let genericLongWords = Set(["ゲーム", "ゲームデザイン", "プロジェクト", "システム", "デザイン", "アプリ", "ユーザー", "アシスタント"].map(searchable))
    private static let stopWords = Set([
        "これ", "それ", "あれ", "もの", "こと", "です", "ます", "した", "する", "して", "ください", "ある", "いる", "について", "よう", "だけ", "教え", "あなた", "今回", "前回", "話題", "質問", "考え", "考える", "答え", "答える", "説明", "できる", "必要", "意味", "どう", "なぜ", "なん", "どんな", "ところ", "って", "やっ", "っけ", "場合", "架空", "ユーザー", "利用者", "内容", "人間", "存在", "世界", "情報", "実際", "いう", "応用", "面白", "面白い", "創作", "yura", "what", "why", "with", "please", "from", "about", "could", "would", "should", "explain", "answer"
    ].map(searchable))
}
