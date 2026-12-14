import Foundation

struct EvolutionSpectrumResult: Codable, Equatable, Sendable {
    struct Bin: Codable, Equatable, Sendable {
        let bin: Int
        let periodSamples: Double
        let cyclesPerSample: Double
        let amplitude: Double
    }

    let sampleCount: Int
    let mean: Double
    let dominantBins: [Int]
    let bins: [Bin]
}

struct EvolutionCapabilityVerification: Codable, Equatable, Sendable {
    struct Check: Codable, Equatable, Sendable {
        let name: String
        let passed: Bool
        let details: String
    }

    let passed: Bool
    let checks: [Check]
    let elapsedMilliseconds: Int
    let verifier: String
}

enum EvolutionSpectrum {
    static let version = "1.0.0"
    static let implementation = "swift.direct-real-dft-v1"
    static let countRange = 8...256
    static let maxMagnitude = 1_000_000.0

    /// Only finite real samples are accepted. No file, script, network request,
    /// expression evaluator or callback can be represented by this interface.
    static func run(_ samples: [Double]) throws -> EvolutionSpectrumResult {
        let count = samples.count
        guard countRange.contains(count), samples.allSatisfy({ $0.isFinite && abs($0) <= maxMagnitude }) else {
            throw EvolutionCapabilityError.invalidSamples
        }

        let size = Double(count)
        let mean = samples.reduce(0, +) / size
        let centered = samples.map { $0 - mean }
        let resolution = max(1, centered.map { abs($0) }.max() ?? 0) * 1e-10
        var bins = [EvolutionSpectrumResult.Bin]()
        bins.reserveCapacity(count / 2)
        for bin in 1...(count / 2) {
            try Task.checkCancellation()
            let omega = 2 * Double.pi * Double(bin) / size
            var real = 0.0
            var imaginary = 0.0
            for (index, value) in centered.enumerated() {
                let angle = omega * Double(index)
                real += value * cos(angle)
                imaginary -= value * sin(angle)
            }
            let scale = (bin * 2 == count ? 1.0 : 2.0) / size
            bins.append(.init(bin: bin, periodSamples: size / Double(bin),
                              cyclesPerSample: Double(bin) / size, amplitude: hypot(real, imaginary) * scale))
        }
        let peak = bins.map(\.amplitude).max() ?? 0
        let dominant = peak <= resolution ? [] : bins.filter { peak - $0.amplitude <= resolution }.map(\.bin)
        return .init(sampleCount: count, mean: mean, dominantBins: dominant, bins: bins)
    }
}

/// Constructs signals from exact short periodic patterns. The expected bins and
/// amplitudes come from their periods and coefficients, outside the DFT code.
enum EvolutionSpectrumVerifier {
    static func verify() throws -> EvolutionCapabilityVerification {
        let start = Date()
        let periodic = [3.5, 1.5, -0.5, 1.5]
        let samples = (0..<16).map { periodic[$0 % periodic.count] }
        let first = try EvolutionSpectrum.run(samples)
        let firstBin = first.bins.first { $0.bin == 4 }

        let phaseShift = [1.5, -0.5, 1.5, 3.5]
        let shifted = try EvolutionSpectrum.run((0..<16).map { phaseShift[$0 % phaseShift.count] })
        let withoutWaves = try EvolutionSpectrum.run(Array(repeating: 2.25, count: 9))
        let high = try EvolutionSpectrum.run((0..<16).map { $0.isMultiple(of: 2) ? 4.5 : 1.5 })

        let multiWave = [2.5, -0.5, -1.5, -0.5]
        let multi = try EvolutionSpectrum.run((0..<16).map { multiWave[$0 % multiWave.count] })
        let phaseInvariant = zip(first.bins, shifted.bins).allSatisfy { near($0.amplitude, $1.amplitude) }
        let rejected = rejects([Double.nan] + Array(repeating: 0, count: 7))
            && rejects(Array(repeating: 0, count: 257))
            && rejects(Array(repeating: 1_000_001, count: 8))
        let maximum = try EvolutionSpectrum.run(Array(repeating: 1, count: EvolutionSpectrum.countRange.upperBound))
        let checks: [EvolutionCapabilityVerification.Check] = [
            .init(name: "既知の周期と振幅", passed: first.dominantBins == [4] && near(first.mean, 1.5)
                  && near(firstBin?.periodSamples, 4) && near(firstBin?.amplitude, 2),
                  details: "16点の周期4・振幅2・平均1.5を識別。"),
            .init(name: "開始位置の影響", passed: phaseInvariant && shifted.dominantBins == [4],
                  details: "巡回シフトで各振幅が変化しないことを照合。"),
            .init(name: "定数列の扱い", passed: withoutWaves.dominantBins.isEmpty && near(withoutWaves.mean, 2.25)
                  && withoutWaves.bins.allSatisfy { near($0.amplitude, 0) },
                  details: "平均値と周期成分を区別。"),
            .init(name: "最高周波数の振幅", passed: high.dominantBins == [8] && near(high.bins.last?.amplitude, 1.5),
                  details: "2点周期の振幅を2倍しないことを照合。"),
            .init(name: "複数成分の分離", passed: multi.dominantBins == [4] && near(multi.bins[3].amplitude, 2)
                  && near(multi.bins.last?.amplitude, 0.5),
                  details: "4点周期と2点周期が同時に入った信号を分離。"),
            .init(name: "有限入力と実行の上限", passed: rejected && maximum.bins.count == 128 && maximum.dominantBins.isEmpty,
                  details: "最大256点で完了し、非有限値・範囲外・257点を拒否。")
        ]
        return .init(passed: checks.allSatisfy(\.passed), checks: checks,
                     elapsedMilliseconds: Int(Date().timeIntervalSince(start) * 1_000),
                     verifier: "Verifier ／ 独立した解析解と不変量")
    }

    private static func near(_ value: Double?, _ expected: Double) -> Bool {
        value.map { abs($0 - expected) <= 1e-8 } ?? false
    }

    private static func rejects(_ samples: [Double]) -> Bool {
        do {
            _ = try EvolutionSpectrum.run(samples)
            return false
        } catch EvolutionCapabilityError.invalidSamples { return true }
        catch { return false }
    }
}
