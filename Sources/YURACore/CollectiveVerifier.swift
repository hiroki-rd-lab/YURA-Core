import Foundation

struct CollectiveVerification: Codable, Sendable {
    struct Observation: Codable, Sendable {
        let step: Int
        let baseline: StudioReport.Metrics
        let control: StudioReport.Metrics
        let rms: Double
    }

    let observations: [Observation]
    let final: StudioReport
    let reportMatches: Bool?
    let hasFloorOperation: Bool
    var findings: [String]
    var earlyDifferenceSteps: [Int] { observations.filter { $0.rms > 1e-9 }.map(\.step) }
    var needsEarlierMeasurement: Bool { final.rootMeanSquareChange <= 1e-9 && !earlyDifferenceSteps.isEmpty }

    func reviewing(claimText: String) -> Self {
        var checked = self
        let assertsRounding = claimText.range(of: #"((3|３|三)\s*桁.{0,12}丸め|丸め.{0,12}(3|３|三)\s*桁|rounding to three decimal)"#,
                                              options: [.regularExpression, .caseInsensitive]) != nil
        if assertsRounding && !hasFloorOperation {
            checked.findings.append("原資料との不一致。3桁に丸めるという説明を裏づける演算は実行式から確認できません。")
        }
        return checked
    }

    var markdown: String {
        let rows = observations.map { observation in
            "| \(observation.step) | \(String(format: "%.9g", observation.baseline.variance)) | \(String(format: "%.9g", observation.control.variance)) | \(String(format: "%.9g", observation.rms)) |"
        }.joined(separator: "\n")
        let bullets = findings.isEmpty ? "" : findings.map { "- " + $0 }.joined(separator: "\n")
        return """
        ## Verifierの独立照合

        保存した数式と実行条件から、研究者の解釈を伏せて再計算しました。数値エンジンは既存の検証済み実行器と共通です。

        | 更新 | 基準の分散 | 対照の分散 | 場のRMS差 |
        | ---: | ---: | ---: | ---: |
        \(rows)

        \(bullets)
        """
    }
}

/// Starts from equations and native measurements, never from a model's conclusion.
enum CollectiveVerifier {
    static func inspect(_ design: StudioDesign, reported: StudioReport? = nil) throws -> CollectiveVerification {
        let final = try SimulationStudio.run(design)
        let range = 1...min(5, design.steps)
        let observations = try range.map { step in
            try Task.checkCancellation()
            let report = step == design.steps ? final : try SimulationStudio.run(withSteps(design, step))
            return CollectiveVerification.Observation(step: step, baseline: report.baseline.final,
                                                       control: report.control.final, rms: report.rootMeanSquareChange)
        }
        let fields = design.fields.map(\.id)
        let parameters = design.parameters.map(\.id)
        let operations = try design.fields.flatMap {
            try StudioFormula($0.initial, parameters: parameters, fields: fields).instructions +
                StudioFormula($0.advance, parameters: parameters, fields: fields).instructions
        }
        let floor = operations.contains { instruction in
            if case .math(.floor) = instruction { return true }
            return false
        }
        let matches = reported.map {
            $0.grid == final.grid && $0.steps == final.steps && $0.seed == final.seed && $0.observe == final.observe &&
            $0.baseline.finalStateHash == final.baseline.finalStateHash &&
            $0.repeated.finalStateHash == final.repeated.finalStateHash &&
            $0.control.finalStateHash == final.control.finalStateHash &&
            $0.baseline.final == final.baseline.final && $0.control.final == final.control.final &&
            $0.rootMeanSquareChange == final.rootMeanSquareChange && $0.predictionAgrees == final.predictionAgrees
        }
        var findings = [
            "同じ条件の全状態ハッシュは\(final.reproducible ? "一致" : "不一致")。",
            "予測と最終時点の測定は\(final.predictionAgrees ? "一致" : "不一致")。",
            "数式の構文上、floor演算は\(floor ? "使われています" : "使われていません")。"
        ]
        if let issue = try StudioMachine(design).comparisonIssue {
            findings.append("この比較から仮説は判断できません。" + issue)
        }
        if let matches {
            findings.append(matches ? "保存済みの報告値と再計算結果は一致しました。" : "保存済みの報告値と再計算結果に不一致があります。")
        }
        if final.rootMeanSquareChange <= 1e-9 && observations.contains(where: { $0.rms > 1e-9 }) {
            findings.append("最終時点では消えた差を、途中の時点で確認しました。伝播速度はこの観測だけでは判定できません。")
        }
        return .init(observations: observations, final: final, reportMatches: matches, hasFloorOperation: floor, findings: findings)
    }

    static func withSteps(_ design: StudioDesign, _ steps: Int) -> StudioDesign {
        .init(title: design.title, question: design.question, hypothesis: design.hypothesis, model: design.model,
              units: design.units, assumptions: design.assumptions, limits: design.limits, nextQuestion: design.nextQuestion,
              workTitle: design.workTitle, artDirection: design.artDirection, relatedIDs: design.relatedIDs, grid: design.grid,
              steps: steps, seed: design.seed, fields: design.fields, parameters: design.parameters,
              comparison: design.comparison, observe: design.observe)
    }
}
