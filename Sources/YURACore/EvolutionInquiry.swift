import Foundation

/// A bounded instrument search. Only select a verified design whose executable
/// expressions include a time variable and trigonometry; never parse instructions
/// from its description. The test does not require the proposed spectrum tool.
struct EvolutionInquiry: Codable, Sendable {
    let studyID: UUID
    let sourceID: UUID
    let sourceHash: String
    let checkpointHash: String
    let means: [Double]
    let peaks: [Int]
    let question: String
    let limitation: String

    static func find(in studies: [ResearchProject], archive: ResearchArchive) throws -> Self? {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(800))
        for study in studies.suffix(48).reversed() where study.stage == .completed {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw StudioFault.timeout }
            guard let source = study.assets.last(where: { item in
                item.category == .sourceCode && item.path?.hasSuffix(".json") == true &&
                study.assets.contains { $0.category == .experiment && $0.relatedIDs.contains(item.id) }
            }), let hash = source.sha256,
            let input = try? archive.artifactText(source, in: study),
            let design = try? SimulationStudio.decodeProposal(input), design.steps >= 8,
            let machine = try? StudioMachine(design), machine.cost <= 1_000_000,
            machine.advance.contains(where: { value in
                let time = value.instructions.contains { if case .coordinate(2) = $0 { return true }; return false }
                return time && value.instructions.contains {
                    switch $0 { case .math(.sin), .math(.cos): return true; default: return false }
                }
            }), let measurement = study.assets.first(where: { $0.category == .experiment && $0.relatedIDs.contains(source.id) }),
            let stored = try? archive.artifactText(measurement, in: study),
            let report = try? ScientificJSON.decode(StudioReport.self, stored) else { continue }
            var means = [Double]()
            let result = try machine.run(design.parameters.map(\.value), deadline: deadline) { means.append($0) }
            guard report.baseline.finalStateHash == result.0.finalStateHash,
                  means.count == design.steps, means.allSatisfy({ $0.isFinite && abs($0) <= 1_000_000 }),
                  let lo = means.min(), let hi = means.max(), hi - lo > 1e-9 else { continue }
            let peaks = (1..<(means.count - 1)).compactMap { i in
                means[i] > means[i - 1] && means[i] >= means[i + 1] ? i + 1 : nil
            }
            return .init(studyID: study.id, sourceID: source.id, sourceHash: hash,
                checkpointHash: result.0.finalStateHash, means: means, peaks: peaks,
                question: "時間に依存する三角関数を含む式で、場の平均にはどんな周期が現れるか。観測窓を短くしても同じか。",
                limitation: "終状態のハッシュは再現。平均の局所最大は更新 \(peaks.prefix(8).map(String.init).joined(separator: "、"))（全\(peaks.count)か所）。山の間隔だけでは、重なった周波数の振幅は分離できない。波速や遅延の有無は別途検証が必要。")
        }
        return nil
    }
}
