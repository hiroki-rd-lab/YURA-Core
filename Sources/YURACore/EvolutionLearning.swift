import CryptoKit
import Foundation

enum EvolutionLearningError: LocalizedError, Equatable {
    case unavailable, invalid, capacity, missing, evidence, approval, sensitiveText

    var errorDescription: String? {
        switch self {
        case .unavailable: "学習記録を開けません。"
        case .invalid: "学習記録の対象、適用範囲、または状態を確認してください。"
        case .capacity: "学習記録の保存上限に達しました。"
        case .missing: "指定された指摘またはスキルを確認できません。"
        case .evidence: "この手順を有効にするための検証記録を確認できません。"
        case .approval: "確認したスキルの版と承認内容が一致しません。"
        case .sensitiveText: "認証情報に見える文字列が含まれています。確認できる指摘だけを選んで保存してください。"
        }
    }
}

enum EvolutionLearningScope: String, Codable {
    case once, project, related, preference
}

struct EvolutionFeedback: Codable, Identifiable {
    let id: UUID
    let text: String
    let target: String
    let researchID: UUID?
    let assetID: UUID?
    let scope: EvolutionLearningScope
    let source = "userFeedback"
    let recordedAt: Date

    private enum CodingKeys: String, CodingKey { case id, text, target, researchID, assetID, scope, recordedAt }
}

enum EvolutionSkillStatus: String, Codable {
    case candidate, verifying, verified, awaitingApproval, active, disabled, retired
}

enum EvolutionSkillKind: String, Codable {
    case interactiveReview, methodReview, outcomeReview
}

struct EvolutionSkill: Codable, Identifiable {
    struct Event: Codable, Identifiable {
        var id = UUID()
        let at: Date
        let action: String
        let from: EvolutionSkillStatus?
        let to: EvolutionSkillStatus
        let actor: String
        let reason: String
        let receiptID: UUID?
    }

    struct Use: Codable, Identifiable {
        var id = UUID()
        let taskID: UUID
        let usedAt: Date
        let result: String
        let passed: Bool
    }

    var id = UUID()
    let kind: EvolutionSkillKind
    let title: String
    let purpose: String
    let hypothesis: String
    let feedbackID: UUID
    let scope: EvolutionLearningScope
    let researchID: UUID?
    let appliesTo: String
    let excludedFrom: String
    let prerequisites: [String]
    let steps: [String]
    let tools: [String]
    let permissions: [String]
    let limitations: String
    let createdAt: Date
    var version: Int
    var status: EvolutionSkillStatus
    var verification: EvolutionSkillVerification?
    var uses: [Use]
    var history: [Event]

    var rollback: String { "操作前の作品と研究記録を保持し、スキルを無効化する。検証済みの同じ版は個別承認で再度有効化できる。" }
}

struct EvolutionSkillVerification: Codable, Identifiable {
    struct Sample: Codable {
        let title: String
        let reference: String
        let contentHash: String
        let checks: [String]
        let total: Int
    }
    var id = UUID()
    let ranAt: Date
    let method: String
    let independentVerifier: String
    let fixture: Bool
    let baseline: Sample
    let revised: Sample
    let passed: Bool
    let limitations: String
}

/// HTML is treated as bytes of research evidence; this input is never executed.
struct EvolutionMarkupEvidence {
    let title: String
    let reference: String
    let html: String
}

struct EvolutionLearningState: Codable {
    var version = 1
    var feedback: [EvolutionFeedback] = []
    var skills: [EvolutionSkill] = []
    var schedule = EvolutionReflectionSchedule()
    var reviews: [EvolutionReflectionReport] = []
    var councils: [EvolutionCouncilReport] = []
    var notice: String?
}

@MainActor
final class EvolutionLearning {
    private let folder: URL
    private(set) var state = EvolutionLearningState()
    private(set) var available = false
    var onChange: (() -> Void)?

    init(folder: URL) { self.folder = folder }

    func load() throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        let folderProperties = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard folderProperties.isDirectory == true, folderProperties.isSymbolicLink != true else {
            throw EvolutionLearningError.unavailable
        }
        let file = journal
        if fileManager.fileExists(atPath: file.path) {
            let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard properties.isRegularFile == true, properties.isSymbolicLink != true,
                  let size = properties.fileSize, size <= Self.journalLimit else { throw EvolutionLearningError.unavailable }
            let decoded = try JSONDecoder().decode(EvolutionLearningState.self, from: Data(contentsOf: file))
            guard decoded.version == 1 else { throw EvolutionLearningError.unavailable }
            state = decoded
        } else {
            try persist(state)
        }
        available = true
    }

    func note(_ error: any Error) {
        state.notice = error.localizedDescription
        onChange?()
    }

    @discardableResult
    func recordFeedback(text: String, target: String, researchID: UUID?, scope: String, assetID: UUID? = nil,
                        now: Date = Date()) throws -> UUID {
        guard Self.checked(text, limit: 12_000), Self.checked(target, limit: 600),
              let scope = EvolutionLearningScope(rawValue: scope), scope != .project || researchID != nil else {
            throw EvolutionLearningError.invalid
        }
        guard !Self.looksSensitive(text), !Self.looksSensitive(target) else { throw EvolutionLearningError.sensitiveText }
        let existing = state.feedback.first {
            $0.text == text && $0.target == target && $0.researchID == researchID && $0.assetID == assetID && $0.scope == scope
        }
        if let existing { return existing.id }
        let observation = EvolutionFeedback(id: UUID(), text: text, target: target, researchID: researchID,
                                            assetID: assetID, scope: scope, recordedAt: now)
        try change { snapshot in
            guard snapshot.feedback.count < 800 else { throw EvolutionLearningError.capacity }
            snapshot.feedback.append(observation)
        }
        return observation.id
    }

    @discardableResult
    func proposeSkill(feedbackID: UUID, now: Date = Date()) throws -> UUID {
        if let existing = state.skills.first(where: { $0.feedbackID == feedbackID }) { return existing.id }
        guard let feedback = state.feedback.first(where: { $0.id == feedbackID }) else { throw EvolutionLearningError.missing }
        let lower = feedback.text.lowercased()
        let kind: EvolutionSkillKind
        if ["操作", "触", "使い方", "インタラク", "controls"].contains(where: lower.contains) {
            kind = .interactiveReview
        } else if ["同じ", "似て", "手段", "再実験", "comparison"].contains(where: lower.contains) {
            kind = .methodReview
        } else {
            kind = .outcomeReview
        }
        let template = Self.template(kind)
        let skill = EvolutionSkill(kind: kind, title: template.title, purpose: template.purpose, hypothesis: template.hypothesis,
            feedbackID: feedback.id, scope: feedback.scope, researchID: feedback.researchID, appliesTo: template.appliesTo,
            excludedFrom: "利用者が意図して情報を伏せたい場合、作品規則と衝突する場合、または対象範囲外。",
            prerequisites: ["対象の成果物または研究記録があり、出典を確認できること。"],
            steps: template.steps, tools: template.tools,
            permissions: ["明示的に選択したローカル資料の確認"], limitations: template.limits, createdAt: now, version: 1,
            status: .candidate, verification: nil, uses: [], history: [
                .init(at: now, action: "proposed", from: nil, to: .candidate, actor: "YURA／手順候補ルール",
                      reason: "本人の指摘を変更せず保存し、適用範囲を引き継いだ。", receiptID: nil)
            ])
        try change { snapshot in
            guard snapshot.skills.count < 250 else { throw EvolutionLearningError.capacity }
            snapshot.skills.append(skill)
        }
        return skill.id
    }

    /// A fixture exercises the checker's behavior. A pass on a real artifact requires a separate measured sample.
    @discardableResult
    func verifySkill(_ id: UUID, before: EvolutionMarkupEvidence? = nil, after: EvolutionMarkupEvidence? = nil,
                     now: Date = Date()) throws -> EvolutionSkillVerification {
        guard let original = state.skills.first(where: { $0.id == id }), [.candidate, .verified, .awaitingApproval].contains(original.status) else {
            throw EvolutionLearningError.missing
        }
        guard original.kind == .interactiveReview, (before == nil) == (after == nil) else { throw EvolutionLearningError.evidence }
        let baseline = try Self.measureMarkup(before ?? Self.fixtureBaseline)
        let revised = try Self.measureMarkup(after ?? Self.fixtureRevised)
        let verification = EvolutionSkillVerification(ranAt: now, method: "HTMLの操作に関する要素を独立に静的照合",
            independentVerifier: "Swift／分析対象の文章を実行しない検査",
            fixture: before == nil, baseline: baseline, revised: revised,
            passed: baseline.contentHash != revised.contentHash && Set(baseline.checks).isStrictSubset(of: Set(revised.checks)),
            limitations: "潜在的な操作手掛かりを確認する静的検査。描画、ポインターでの実動作、理解しやすさは測定していない。")
        try modifySkill(id) { skill in
            let old = skill.status
            skill.verification = verification
            skill.status = verification.passed ? .verified : .candidate
            skill.history.append(.init(at: now, action: "verified", from: old, to: skill.status, actor: "Verifier／Swift",
                                       reason: "\(verification.fixture ? "固定データ" : "選択された成果物")で \(baseline.checks.count) → \(revised.checks.count) 項目。",
                                       receiptID: nil))
        }
        return verification
    }

    func approvalBody(_ id: UUID) throws -> String {
        guard let skill = state.skills.first(where: { $0.id == id }), [.verified, .awaitingApproval, .disabled].contains(skill.status),
              let verification = skill.verification, verification.passed else { throw EvolutionLearningError.evidence }
        #if !YURA_EVOLUTION_SMOKE
        guard !verification.fixture else { throw EvolutionLearningError.evidence }
        #endif
        return """
        スキル　\(skill.title)
        ID　\(skill.id.uuidString)
        版　\(skill.version)
        適用範囲　\(skill.scope.rawValue)
        研究　\(skill.researchID?.uuidString ?? "指定なし")
        検証　\(verification.id.uuidString) ／ \(verification.fixture ? "固定データ" : "保存済み資料") ／ \(verification.baseline.checks.count) → \(verification.revised.checks.count)
        手順　\(skill.steps.joined(separator: " ／ "))
        権限変更・外部通信なし
        """
    }

    func markSkillApprovalPending(_ id: UUID, now: Date = Date()) throws {
        _ = try approvalBody(id)
        try modifySkill(id) { skill in
            guard skill.status == .verified else { return }
            skill.history.append(.init(at: now, action: "approvalRequested", from: .verified, to: .awaitingApproval,
                                       actor: "YURA", reason: "ローカルで検証した手順の確認を依頼。", receiptID: nil))
            skill.status = .awaitingApproval
        }
    }

    func disableSkill(_ id: UUID, now: Date = Date()) throws {
        try modifySkill(id) { skill in
            guard skill.status == .active else { throw EvolutionLearningError.invalid }
            skill.status = .disabled
            skill.history.append(.init(at: now, action: "disabled", from: .active, to: .disabled, actor: "localUser",
                                       reason: "今後の適用を停止。以前の使用の記録は保全。", receiptID: nil))
        }
    }

    func applicableSkills(kind: String, researchID: UUID?) -> [EvolutionSkill] {
        let supported = EvolutionSkillKind(rawValue: kind)
        return state.skills.filter { skill in
            guard skill.kind == supported, skill.status == .active, skill.verification?.passed == true else { return false }
            switch skill.scope {
            case .once: return skill.uses.isEmpty && (skill.researchID == nil || skill.researchID == researchID)
            case .project: return researchID != nil && skill.researchID == researchID
            case .related, .preference: return true
            }
        }.suffix(4).reversed().map { $0 }
    }

    /// The caller supplies typed research evidence and the stable ID of the work being checked.
    @discardableResult
    func inspectWithSkill(_ id: UUID, taskID: UUID, researchID: UUID?, sample: EvolutionMarkupEvidence,
                          now: Date = Date()) throws -> EvolutionSkillVerification.Sample {
        guard let skill = state.skills.first(where: { $0.id == id }), skill.status == .active else {
            throw EvolutionLearningError.invalid
        }
        if let previous = skill.uses.first(where: { $0.taskID == taskID }) {
            guard previous.result.contains(Self.hash(sample.html)),
                  previous.result.contains("資料ID \(sample.reference) ／"),
                  [.related, .preference].contains(skill.scope) ||
                    (skill.scope == .once && skill.researchID == nil) || skill.researchID == researchID else {
                throw EvolutionLearningError.evidence
            }
            return try Self.measureMarkup(sample)
        }
        guard applicableSkills(kind: EvolutionSkillKind.interactiveReview.rawValue, researchID: researchID)
            .contains(where: { $0.id == id }) else { throw EvolutionLearningError.invalid }
        let measurement = try Self.measureMarkup(sample)
        let report = "HTML静的照合 \(measurement.checks.count)/\(measurement.total)。資料ID \(measurement.reference) ／ SHA-256 \(measurement.contentHash)"
        try recordSkillUse(id, taskID: taskID, evidence: report, passed: measurement.checks.count == measurement.total, now: now)
        return measurement
    }

    func recordSkillUse(_ id: UUID, taskID: UUID, evidence: String, passed: Bool, now: Date = Date()) throws {
        guard Self.checked(evidence, limit: 1_500), !Self.looksSensitive(evidence) else { throw EvolutionLearningError.invalid }
        try modifySkill(id) { skill in
            guard skill.status == .active else { throw EvolutionLearningError.invalid }
            if skill.uses.contains(where: { $0.taskID == taskID }) { return }
            guard skill.uses.count < 350, skill.scope != .once || skill.uses.isEmpty else { throw EvolutionLearningError.capacity }
            skill.uses.append(.init(taskID: taskID, usedAt: now, result: evidence, passed: passed))
        }
    }

    fileprivate func modifySkill(_ id: UUID, _ body: (inout EvolutionSkill) throws -> Void) throws {
        try change { snapshot in
            guard let index = snapshot.skills.firstIndex(where: { $0.id == id }) else { throw EvolutionLearningError.missing }
            try body(&snapshot.skills[index])
        }
    }

    func change(_ body: (inout EvolutionLearningState) throws -> Void) throws {
        guard available else { throw EvolutionLearningError.unavailable }
        var candidate = state
        candidate.notice = nil
        try body(&candidate)
        try persist(candidate)
        state = candidate
        onChange?()
    }

    static func checked(_ text: String, limit: Int) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= limit
    }

    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func looksSensitive(_ value: String) -> Bool {
        let pattern = #"(?i)-----BEGIN [A-Z ]*PRIVATE KEY-----|\b(?:sk-[a-z0-9_-]{12,}|gh[pousr]_[a-z0-9]{18,}|github_pat_[a-z0-9_]{18,}|AKIA[A-Z0-9]{16})\b|\beyJ[\w-]{10,}\.eyJ[\w-]{10,}\.[\w-]{10,}\b|\b(?:authorization\s*[:=]\s*bearer\s+|(?:api[_ -]?key|client[_ -]?secret|access[_ -]?token|password)\s*[:=]\s*["']?)[^\s"'<>]{6,}"#
        return value.range(of: pattern, options: .regularExpression) != nil
    }

    private static let journalLimit = 12_000_000
    private var journal: URL { folder.appendingPathComponent("learning.json") }

    private func persist(_ candidate: EvolutionLearningState) throws {
        let data = try JSONEncoder().encode(candidate)
        guard data.count <= Self.journalLimit else { throw EvolutionLearningError.capacity }
        try data.write(to: journal, options: .atomic)
    }
}

extension EvolutionLearning {
    func enableSkill(_ id: UUID, receipt: EvolutionGateReceipt, now: Date = Date()) throws {
        guard receipt.operation.kind == .enableSkill,
              UUID(uuidString: receipt.operation.target) == id,
              receipt.operation.body == (try approvalBody(id)) else { throw EvolutionLearningError.approval }
        try modifySkill(id) { skill in
            guard !skill.history.contains(where: { $0.receiptID == receipt.id }) else { throw EvolutionLearningError.approval }
            let old = skill.status
            skill.status = .active
            let action = old == .disabled ? "restored" : "enabled"
            skill.history.append(.init(at: now, action: action, from: old, to: .active, actor: "localUser",
                                       reason: "内容と版を照合した承認。", receiptID: receipt.id))
        }
    }

    func restoreSkill(_ id: UUID, receipt: EvolutionGateReceipt, now: Date = Date()) throws {
        guard state.skills.first(where: { $0.id == id })?.status == .disabled else { throw EvolutionLearningError.invalid }
        try enableSkill(id, receipt: receipt, now: now)
    }

    private static var fixtureBaseline: EvolutionMarkupEvidence {
        .init(title: "手掛かりのない固定データ", reference: "fixture:baseline", html: "<canvas></canvas>")
    }

    private static var fixtureRevised: EvolutionMarkupEvidence {
        .init(title: "操作と観測の手掛かりがある固定データ", reference: "fixture:revision", html: """
        <label for="rate">係数</label><input id="rate" type="range">
        <canvas aria-label="操作可能な格子"></canvas>
        <output aria-live="polite">基準と対照の実測値</output>
        <button>リセット</button>
        """)
    }

    struct Template {
        let title: String
        let purpose: String
        let hypothesis: String
        let appliesTo: String
        let steps: [String]
        let tools: [String]
        let limits: String
    }

    private static func template(_ kind: EvolutionSkillKind) -> Template {
        switch kind {
        case .interactiveReview:
            return .init(title: "体験の手掛かりを確かめる", purpose: "操作と結果の対応を、最初に触れる時点で見つけられるか調べる。",
                hypothesis: "操作の対象、観測の変化、初期化の手掛かりが見えにくかった可能性がある。",
                appliesTo: "作品の題材と表現を変えずに、操作から発見に進めるか確認する場面。",
                steps: ["対象の版と、利用者の指摘を確認する。",
                        "最初に触れる要素、触れた結果の観測欄、やり直す操作を見つける。",
                        "初版と変更後を同じ条件で静的に照合する。",
                        "実際に触れたときの反応は別途記録し、読み取りやすさは利用者の評価を待つ。"],
                tools: ["HTMLの静的な要素照合"], limits: "ラベルや専用欄の存在を確認する。作品の解釈、描画、芸術的評価は対象外。")
        case .methodReview:
            return .init(title: "研究手段の差を照合する", purpose: "研究の方法をタイトルだけで判断する重複を減らす。",
                hypothesis: "題材が変わっても、実行した計算・描画・操作が再利用されていた可能性がある。",
                appliesTo: "新しい方法を試したと報告する研究、または過去の研究との比較。",
                steps: ["更新式、実行条件、描画、操作、出典として使用した資産を列挙する。",
                        "どの資産が再利用され、どこを新規に実装したか比較する。",
                        "意図した追試の場合は、同じ方法を採用した理由を記録する。"],
                tools: ["研究アーカイブの参照"], limits: "同一ハッシュは同一資産の証拠。異なるハッシュだけでは方法の違いを示せない。")
        case .outcomeReview:
            return .init(title: "期待と実測を照合する", purpose: "指摘された期待と、実際に確認した結果を分ける。",
                hypothesis: "作業の完了条件や期待していた結果が共有されていなかった可能性がある。",
                appliesTo: "研究やタスクの結果に対して具体的な指摘を受けた場面。",
                steps: ["元の依頼と指摘を確認する。", "期待した結果と観測した結果を別々に記録する。",
                        "不足した証拠があれば再計測し、判断できない点を保留する。"],
                tools: ["タスク台帳の参照"], limits: "判断対象ごとに適切な測定方法が必要。")
        }
    }

    private static func measureMarkup(_ sample: EvolutionMarkupEvidence) throws -> EvolutionSkillVerification.Sample {
        guard checked(sample.title, limit: 600), checked(sample.reference, limit: 450), checked(sample.html, limit: 1_500_000),
              !looksSensitive(sample.title), !looksSensitive(sample.reference) else { throw EvolutionLearningError.evidence }
        let markup = sample.html
            .replacingOccurrences(of: #"(?is)<!--.*?-->"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?is)<(script|style)\b[^>]*>.*?</\1\s*>"#, with: "", options: .regularExpression)
        let checks: [(String, String)] = [
            ("操作の名前", #"(?is)<label\b[^>]*>\s*[^<>\s]|<(?:input|canvas|button|select)\b[^>]*\baria-label(?:ledby)?\s*="#),
            ("変化を表示する要素", #"(?is)<output\b|\baria-live\s*=\s*["'](?:polite|assertive)["']|\bid\s*=\s*["'](?:rms|result|measurement|metrics)["']"#),
            ("やり直しの手掛かり", #"(?is)<button\b[^>]*(?:\bid\s*=\s*["'](?:reset|replay|clear)[^"']*["']|>\s*(?:リセット|初期化|初期状態|やり直|Restart|Reset|Replay)|>[^<]{0,25}もう一度)"#),
            ("比較条件の手掛かり", #"(?is)基準.{0,65}対照|対照.{0,65}基準|比較条件|baseline.{0,65}(?:control|compare)|左右の[^<]{1,20}(?:揃え|そろえ|比較)"#),
            ("キーボード操作の手掛かり", #"(?is)<(?:canvas|svg)\b(?=[^>]*\btabindex\s*=\s*["']0["'])(?=[^>]*\baria-label\s*=\s*["'][^"']*(?:キー|Enter|Space|arrow))[^>]*>"#),
            ("複数の図に個別の観測表示", #"(?is)<figcaption\b[^>]*>.{0,200}?<output\b.{0,200}?</figcaption>.{0,2000}?<figcaption\b[^>]*>.{0,200}?<output\b"#)
        ]
        let confirmed = checks.compactMap { name, pattern in markup.range(of: pattern, options: .regularExpression) == nil ? nil : name }
        return .init(title: sample.title, reference: sample.reference, contentHash: hash(sample.html),
                     checks: confirmed, total: checks.count)
    }
}
