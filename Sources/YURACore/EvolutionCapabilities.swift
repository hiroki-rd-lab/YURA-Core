import CryptoKit
import Foundation

enum EvolutionCapabilityError: LocalizedError {
    case invalidSamples
    case invalidState
    case invalidApproval
    case noMeasurement
    case unavailable
    case capacity

    var errorDescription: String? {
        switch self {
        case .invalidSamples: "等間隔の実数を8〜256点入力してください。有限値で絶対値は100万以下にしてください。"
        case .invalidState: "現在の能力の状態ではこの操作を実行できません。"
        case .invalidApproval: "提示済みの能力、バージョン、検証結果と承認が一致しません。"
        case .noMeasurement: "選択した研究で周期駆動を含む式と終状態を再確認できません。別の研究を選んでください。"
        case .unavailable: "能力の台帳を開けません。"
        case .capacity: "能力の保管上限に達しました。"
        }
    }
}

enum EvolutionCapabilityStage: String, Codable {
    case candidate, failed, awaitingApproval, active, disabled, rejected
}

struct EvolutionCapabilityDescriptor: Codable, Identifiable {
    let id: String
    let name: String
    let objective: String
    let input: String
    let output: String
    let implementation: String
    let requirements: [String]
    let dependencies: [String]
    let environment: String
    let version: String
    let verification: String
    let limits: [String]
    let restore: String

    static let spectrum = Self(id: "numeric.spectrum", name: "周期成分の比較", objective: "等間隔に観測した時系列を周波数と振幅に分け、周期の候補を記録する。",
        input: "8〜256個の有限実数。サンプル間隔は一定とする。", output: "平均、周波数ビン、周期（サンプル数）、振幅、最大振幅のビン。",
        implementation: EvolutionSpectrum.implementation, requirements: ["型付き数値入力", "端末内の計算"],
        dependencies: [], environment: "YURAのSwift実行器", version: EvolutionSpectrum.version,
        verification: "独立した解析解・巡回シフト・最高周波数・入力上限と照合する。",
        limits: ["サンプリング間隔の入力を持たないため、Hzには変換しない。", "標本窓に整数個の周期が入らない場合は漏れが出る。",
                 "ピークは周期の候補。因果関係や統計的な有意性を示さない。", "外部通信、生成コード実行、外部ファイルの読み書きは含まない。"],
        restore: "個別に無効化できる。記録を保持したまま同じ版を復元候補に戻し、使用前に再承認する。")

    static let builtIns: [Self] = [
        .init(id: "numeric.grid", name: "数理モデルの格子実験", objective: "有限の式でモデルを実行し、再現性と対照条件を照合する。",
              input: "検証済みの更新式と条件", output: "実測、ハッシュ、比較", implementation: "SimulationStudio",
              requirements: ["研究室の実験権限"], dependencies: ["研究アーカイブ"], environment: "YURAのSwift実行器", version: "既存",
              verification: "数値の再計算と保存済みハッシュを照合する。",
              limits: ["周期格子の主な記録は終端統計。任意の時系列の周波数分析は行わない。"], restore: "研究資産は研究室で保持する。"),
        .init(id: "literature.discovery", name: "学術文献検索", objective: "文献の出典と確認範囲を記録する。", input: "検索語と選択した提供元", output: "書誌、抄録、利用条件付きの本文",
              implementation: "Research Lab", requirements: ["各検索の既存の外部通信承認"], dependencies: ["登録済みの文献API"],
              environment: "研究室", version: "既存", verification: "取得元、確認範囲、論文の識別子を照合する。",
              limits: ["通信先ごとの利用規程、承認、取得可能範囲に従う。"], restore: "各研究の文献記録を保持する。"),
        .init(id: "workspace.documents", name: "専用領域の資料操作", objective: "専用作業領域内で資料を確認し、準備する。", input: "既存ツールの型付き操作", output: "保存先と成果物の検証",
              implementation: "Task Workspace", requirements: ["既存の作業領域・操作の権限"], dependencies: [], environment: "タスク画面", version: "既存",
              verification: "保存内容とファイルのハッシュを確認する。",
              limits: ["既存ツールの承認と操作範囲に従う。"], restore: "既存成果物は作業領域に残る。"),
        .init(id: "collective.verify", name: "協調実行と独立確認", objective: "担当を分け、数値と成果物を確認する。", input: "目的、先行作業、限定資料", output: "計画、実行、照合、引き継ぎ",
              implementation: "Collective Runtime", requirements: ["担当別の既存権限と資源制限"], dependencies: ["担当の割り当て"],
              environment: "協調画面", version: "既存", verification: "再計算と成果の実在、元の行や式を照合する。",
              limits: ["設定されたモデルと権限に従う。"], restore: "中断済みの台帳を保持する。")
    ]
}

struct EvolutionCapabilityProposal: Codable, Identifiable {
    struct Event: Codable {
        let action: String
        let at: Date
        let actor: String
    }

    let id: UUID
    let name: String
    let objective: String
    let researchID: UUID?
    let version: String
    let implementation: String
    let gap: String
    let alternatives: [String]
    let requirements: [String]
    let limits: [String]
    var stage = EvolutionCapabilityStage.candidate
    var verification: EvolutionCapabilityVerification?
    var history: [Event]
    var approvalID: UUID?
    var approvalEpoch = UUID()
    var inquiry: EvolutionInquiry?

    var approvalBody: String {
        struct Manifest: Encodable {
            let id: UUID
            let name: String
            let objective: String
            let researchID: UUID?
            let version: String
            let implementation: String
            let gap: String
            let alternatives: [String]
            let requirements: [String]
            let limits: [String]
            let verification: EvolutionCapabilityVerification?
            let approvalEpoch: UUID
            let inquiry: EvolutionInquiry?
        }
        let target = Manifest(id: id, name: name, objective: objective, researchID: researchID,
                              version: version, implementation: implementation, gap: gap, alternatives: alternatives,
                              requirements: requirements, limits: limits, verification: verification, approvalEpoch: approvalEpoch, inquiry: inquiry)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(target) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

struct EvolutionCapabilityUse: Codable, Identifiable {
    let id: UUID
    let capabilityID: UUID
    let researchID: UUID?
    let task: String
    let at: Date
    let elapsedMilliseconds: Int
    let sourceSHA256: String
    let result: EvolutionSpectrumResult
}

struct EvolutionCapabilityState: Codable {
    var version = 1
    var catalog = EvolutionCapabilityDescriptor.builtIns
    var proposals: [EvolutionCapabilityProposal] = []
    var usages: [EvolutionCapabilityUse] = []
}

@MainActor
final class EvolutionCapabilities {
    private static let storageLimit = 4 * 1_024 * 1_024
    private let folder: URL
    private var loaded = false
    private(set) var state = EvolutionCapabilityState()

    init(folder: URL) {
        self.folder = folder
    }

    func load() throws {
        let fileManager = FileManager.default
        let folderState = try? fileManager.attributesOfItem(atPath: folder.path)
        if folderState == nil {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        guard (try fileManager.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType) == .typeDirectory else {
            throw EvolutionCapabilityError.unavailable
        }
        if let attributes = try? fileManager.attributesOfItem(atPath: journalURL.path) {
            guard (attributes[.type] as? FileAttributeType) == .typeRegular,
                  (attributes[.size] as? Int ?? Int.max) <= Self.storageLimit else { throw EvolutionCapabilityError.unavailable }
            var saved = try JSONDecoder().decode(EvolutionCapabilityState.self, from: Data(contentsOf: journalURL))
            guard saved.version == state.version, saved.proposals.count <= 24, saved.usages.count <= 120 else {
                throw EvolutionCapabilityError.unavailable
            }
            saved.catalog = EvolutionCapabilityDescriptor.builtIns
            state = saved
        }
        loaded = true
    }

    func proposal(_ id: UUID) -> EvolutionCapabilityProposal? {
        state.proposals.first { $0.id == id }
    }

    /// An observed failure of an endpoint-only measurement is a tool gap,
    /// not a reason to enlarge an agent's permissions.
    func proposeSpectrum(researchID: UUID? = nil, inquiry: EvolutionInquiry? = nil) throws -> UUID {
        guard loaded else { throw EvolutionCapabilityError.unavailable }
        if let inquiry, inquiry.studyID != researchID { throw EvolutionCapabilityError.invalidState }
        if let current = state.proposals.first(where: {
            $0.implementation == EvolutionSpectrum.implementation && $0.version == EvolutionSpectrum.version
        }) {
            guard current.stage != .rejected else { throw EvolutionCapabilityError.invalidApproval }
            return current.id
        }
        guard state.proposals.count < 24 else { throw EvolutionCapabilityError.capacity }

        let tool = EvolutionCapabilityDescriptor.spectrum
        let draft = EvolutionCapabilityProposal(id: UUID(), name: tool.name, objective: tool.objective, researchID: researchID,
            version: tool.version, implementation: tool.implementation,
            gap: inquiry.map { $0.question + " " + $0.limitation } ??
                 "問い「観測窓の長さで周期の判定は変わるか」。既存の終端統計で、途中で変化する複数の周期は区別できない。",
            alternatives: ["短い系列なら山の間隔を直接数える。成分が混ざる場合は識別しにくい。",
                           "既存の格子実験を繰り返して中間値を取る。異なる周波数の振幅比較は別途必要。"],
            requirements: tool.requirements, limits: tool.limits, history: [
                .init(action: "観測手段の不足を記録。既存手段と小型の検証候補を比較した。", at: Date(), actor: "YURA"),
                .init(action: "Engineerの組み込み試作を割り当て。入力は型付きの数値列。", at: Date(), actor: "Engineer")
            ], inquiry: inquiry)
        var next = state
        next.proposals.append(draft)
        try save(next)
        return draft.id
    }

    @discardableResult
    func verify(_ id: UUID) throws -> EvolutionCapabilityProposal {
        guard let draft = proposal(id), draft.stage == .candidate, isCurrent(draft) else {
            throw EvolutionCapabilityError.invalidState
        }
        let check = try EvolutionSpectrumVerifier.verify()
        return try edit(id) {
            $0.verification = check
            $0.stage = check.passed ? .awaitingApproval : .failed
            $0.history.append(.init(action: check.passed ? "独立照合6項目が通過。登録の承認待ち。"
                                                          : "独立照合で不一致が発生。登録保留。", at: Date(), actor: "Verifier"))
        }
    }

    func activate(_ id: UUID, receipt: EvolutionGateReceipt) throws {
        guard let draft = proposal(id), draft.stage == .awaitingApproval, draft.verification?.passed == true, isCurrent(draft) else {
            throw EvolutionCapabilityError.invalidState
        }
        let body = draft.approvalBody
        guard !body.isEmpty, receipt.operation.kind == .activateCapability,
              receipt.operation.target == id.uuidString, receipt.operation.body == body,
              !state.proposals.contains(where: { $0.approvalID == receipt.id }) else { throw EvolutionCapabilityError.invalidApproval }
        guard !state.proposals.contains(where: { $0.stage == .active && $0.implementation == draft.implementation && $0.id != id }) else {
            throw EvolutionCapabilityError.invalidState
        }
        try edit(id) {
            $0.stage = .active
            $0.approvalID = receipt.id
            $0.history.append(.init(action: "検証済みの版を登録。承認ID \(receipt.id.uuidString)。", at: Date(), actor: "Macの本人確認"))
        }
    }

    func reject(_ id: UUID) throws {
        guard proposal(id)?.stage == .awaitingApproval else { throw EvolutionCapabilityError.invalidState }
        try edit(id) {
            $0.stage = .rejected
            $0.history.append(.init(action: "登録を却下。", at: Date(), actor: "利用者"))
        }
    }

    func deactivate(_ id: UUID) throws {
        guard proposal(id)?.stage == .active else { throw EvolutionCapabilityError.invalidState }
        try edit(id) {
            $0.stage = .disabled
            $0.history.append(.init(action: "能力を無効化。試験結果と利用履歴を保管。", at: Date(), actor: "利用者"))
        }
    }

    func restore(_ id: UUID) throws {
        guard let draft = proposal(id), draft.stage == .disabled, draft.verification?.passed == true, isCurrent(draft) else {
            throw EvolutionCapabilityError.invalidState
        }
        try edit(id) {
            $0.stage = .awaitingApproval
            $0.approvalEpoch = UUID()
            $0.history.append(.init(action: "保存していた版を復元候補に戻した。この版を使うには改めて承認が必要。", at: Date(), actor: "利用者"))
        }
    }

    func runSpectrum(_ id: UUID, samples: [Double], task: String) throws -> EvolutionSpectrumResult {
        guard let available = proposal(id), available.stage == .active, available.approvalID != nil,
              available.verification?.passed == true, isCurrent(available) else { throw EvolutionCapabilityError.invalidState }
        guard state.usages.count < 120 else { throw EvolutionCapabilityError.capacity }
        let started = Date()
        let result = try EvolutionSpectrum.run(samples)
        // Retain identifiers and the data fingerprint. The input samples and
        // arbitrary label text are not needed to audit a use of the capability.
        let data = try JSONEncoder().encode(samples)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let record = EvolutionCapabilityUse(id: UUID(), capabilityID: id, researchID: available.researchID,
            task: UUID(uuidString: task)?.uuidString ?? "手動計測", at: Date(),
            elapsedMilliseconds: Int(Date().timeIntervalSince(started) * 1_000), sourceSHA256: hash, result: result)
        var next = state
        next.usages.append(record)
        try save(next)
        return result
    }

    private var journalURL: URL { folder.appendingPathComponent("capabilities.json", isDirectory: false) }

    private func isCurrent(_ proposal: EvolutionCapabilityProposal) -> Bool {
        proposal.implementation == EvolutionSpectrum.implementation && proposal.version == EvolutionSpectrum.version
    }

    @discardableResult
    private func edit(_ id: UUID, _ change: (inout EvolutionCapabilityProposal) -> Void) throws -> EvolutionCapabilityProposal {
        var next = state
        guard let index = next.proposals.firstIndex(where: { $0.id == id }) else {
            throw EvolutionCapabilityError.invalidState
        }
        change(&next.proposals[index])
        try save(next)
        return state.proposals[index]
    }

    private func save(_ next: EvolutionCapabilityState) throws {
        guard loaded else { throw EvolutionCapabilityError.unavailable }
        let data = try JSONEncoder().encode(next)
        guard data.count <= Self.storageLimit else { throw EvolutionCapabilityError.capacity }
        try data.write(to: journalURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journalURL.path)
        state = next
    }
}
