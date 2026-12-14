import AppKit
import WebKit

@main
struct StudioSimulationSmoke {
    struct TestFailure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    static func design(advance: String = "a + diff*lap(a)", grid: Int = 24,
                       steps: Int = 32, workTitle: String = "拡散する灯") -> StudioDesign {
        .init(title: "周期境界の拡散", question: "拡散係数は斑点の変化をどう変えるか。",
              hypothesis: "係数が大きいと観測場の分散が下がる。", model: "四近傍の拡散。",
              units: "無次元", assumptions: "境界は周期的。", limits: "格子幅と有限の更新回数。",
              nextQuestion: "初期条件を変えると同じ傾向になるか。", workTitle: workTitle,
              artDirection: "場に触れて拡散を観察。", grid: grid, steps: steps, seed: 987_654_321,
              fields: [.init(id: "a", initial: "rand()+0.2*cos(x*pi)", advance: advance)],
              parameters: [.init(id: "diff", label: "拡散係数", min: 0, max: 0.2, value: 0)],
              comparison: .init(parameter: "diff", value: 0.19, prediction: .varianceLower),
              observe: "a")
    }

    static func check(_ condition: Bool, _ label: String) throws {
        if !condition { throw TestFailure(reason: label) }
    }

    static func rejected(_ label: String, fault: StudioFault, operation: () throws -> Void) throws {
        do {
            try operation()
            throw TestFailure(reason: "Unsafe or invalid computation accepted: " + label)
        } catch let actual as StudioFault {
            try check(actual == fault, "Unexpected failure for " + label)
        }
    }

    static func verifyRunner() throws -> StudioReport {
        let sample = design()
        let report = try SimulationStudio.run(sample)
        try check(report.reproducible && report.predictionAgrees, "Seeded baseline and prediction")
        try check(abs(report.baseline.initial.mean - report.control.final.mean) < 1e-12,
                  "Independent periodic diffusion mass check")
        try check(report.rootMeanSquareChange > 0.05 && report.control.final.variance < report.baseline.final.variance,
                  "A changed condition produces a lower variance")
        try check(report.baseline.finalStateHash == report.repeated.finalStateHash
                  && report.control.finalStateHash != report.repeated.finalStateHash, "Complete state hashes expected")
        for expression in ["unknown(1)", "a.value", "a[0]", "while(1)", "a; a+1"] {
            try rejected(expression, fault: .formula) { _ = try StudioMachine(design(advance: expression)) }
        }
        try rejected("grid too large", fault: .invalid) { _ = try StudioMachine(design(grid: 41)) }
        let costly = Array(repeating: "lap(a)", count: 28).joined(separator: "+")
        try rejected("operation budget", fault: .budget) { _ = try StudioMachine(design(advance: costly, grid: 40)) }
        try rejected("deadline", fault: .timeout) {
            _ = try StudioMachine(sample).run([0], deadline: .now.advanced(by: .seconds(-1)))
        }
        try rejected("non-finite intermediate", fault: .unstable) {
            _ = try SimulationStudio.run(design(advance: "min(1,1/0)"))
        }
        let maliciousMarkup = design(workTitle: "text </script><title>LABEL")
        let escaped = try SimulationStudio.source(maliciousMarkup)
        try check(!escaped.contains("</script>") && escaped.contains(#"\u003c/script\u003e"#), "HTML delimiter escaping")
        print("PASS seeded repetition, changed parameter, mass conservation, grammar isolation, time and workload caps")
        return report
    }

    @MainActor
    static func verifyPreview(_ report: StudioReport) async throws {
        let preview = ResearchPreview()
        try await preview.show(title: "Studio preview test", html: SimulationStudio.preview(design()))
        defer { preview.close() }
        guard let view = preview.view else { throw TestFailure(reason: "Missing isolated WebKit instance") }
        func js(_ expression: String) async throws -> Any? { try await view.evaluateJavaScript(expression) }
        func wait(_ label: String, _ expression: String) async throws {
            let until = ContinuousClock.now.advanced(by: .seconds(5))
            while ContinuousClock.now < until {
                if (try? await js(expression)) as? Bool == true { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw TestFailure(reason: label)
        }
        try await wait("Initial drawing", """
            document.querySelector('#reading')?.dataset.step === '0'
            && !document.querySelector('#warning').textContent
            && Boolean(document.querySelector('#renderer').textContent)
            """)
        guard let initial = try await js("Number(document.querySelector('#reading').dataset.mean)") as? Double else {
            throw TestFailure(reason: "Missing initial browser mean")
        }
        try check(abs(initial - report.baseline.initial.mean) < 1e-13, "Swift versus browser initial numeric field")
        _ = try await js("document.querySelector('#step').click(); true")
        try await wait("Step advanced", "document.querySelector('#reading').dataset.step === '1'")
        _ = try await js("""
            const control = document.querySelector('input[type=range]');
            control.value = '0.19';
            control.dispatchEvent(new Event('change'));
            for (let i=0; i<32; i++) document.querySelector('#step').click();
            true
            """)
        guard let changed = try await js("Number(document.querySelector('#reading').dataset.variance)") as? Double else {
            throw TestFailure(reason: "Missing browser variance")
        }
        try check(abs(changed - report.control.final.variance) < 1e-13, "Swift versus browser comparison variance")
        _ = try await js("document.querySelector('#run').click(); true")
        try await wait("Browser execution advances", "Number(document.querySelector('#reading').dataset.step) > 32")
        _ = try await js("document.querySelector('#pause').click(); true")
        let paused = try await js("Number(document.querySelector('#reading').dataset.step)") as? Int
        try await Task.sleep(for: .milliseconds(350))
        let later = try await js("Number(document.querySelector('#reading').dataset.step)") as? Int
        try check(paused == later, "Pause stops updates")
        _ = try await js("document.querySelector('#run').click(); true")
        try await wait("Resumes", "Number(document.querySelector('#reading').dataset.step) > \(paused ?? 32)")
        _ = try await js("document.querySelector('#stop').click(); true")
        try await wait("Force-stop releases the active simulation", "document.querySelector('#run').disabled && document.querySelector('#warning').textContent.includes('強制停止')")
        _ = try await js("document.querySelector('#reset').click(); true")
        try await wait("Reset after force-stop", "document.querySelector('#reading').dataset.step === '0' && !document.querySelector('#run').disabled")
        let noBridge = try await js("!window.webkit?.messageHandlers?.yura") as? Bool
        try check(noBridge == true, "No application bridge")
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("yura-studio-fixture-" + UUID().uuidString)
        try "synthetic-file-that-must-not-be-read".write(to: marker, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: marker) }
        let denied = try await view.callAsyncJavaScript("""
        const blocked = [];
        document.addEventListener('securitypolicyviolation', event => blocked.push(event.effectiveDirective));
        const urls = ['https://example.invalid/yura-test', fileURL];
        const accepted = await Promise.all(urls.map(url => fetch(url).then(() => true, () => false)));
        await new Promise(resolve => setTimeout(resolve, 50));
        return accepted.every(result => result === false) && blocked.includes('connect-src');
        """, arguments: ["fileURL": marker.absoluteString], in: nil, contentWorld: .page) as? Bool
        try check(denied == true, "WebKit blocks network and synthetic local-file reads")
        let localControl = try await js("""
        (() => {
          const baseline = createStudio([0], 987654321);
          const painted = createStudio([0], 987654321);
          painted.paint(301, 1);
          baseline.update();
          painted.update();
          return Math.abs(baseline.observed[301] - painted.observed[301]) > 1e-6 &&
              baseline.observed[0] === painted.observed[0];
        })()
        """) as? Bool
        try check(localControl == true, "A painted coefficient changes only the selected cell during the first step")
        let renderer = try await js("document.querySelector('#renderer').textContent") as? String ?? "未取得"
        print("PASS Mac WebKit preview, Swift/browser mean, parameter change, stepping, pause/resume, stop/reset. \(renderer)")
    }

    @MainActor
    static func main() throws {
        let report = try verifyRunner()
        guard CommandLine.arguments.contains("--preview") else { return }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                try await verifyPreview(report)
                app.terminate(nil)
            } catch {
                FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }
}
