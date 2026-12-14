import AppKit
import WebKit

@main
@MainActor
enum StudioLabMacSmoke {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func main() throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 || arguments.count == 4 else {
            throw Failure(message: "Pass a WebKit bundle, a new data directory, and optionally --hold-preview.")
        }
        let store = URL(fileURLWithPath: arguments[2], isDirectory: true)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let storage = LocalDataStore(folder: store)
        try storage.prepare()
        try storage.write(LocalData(), to: storage.dataURL)
        let router = EngineRouter([OllamaEngine(service: OllamaService())])
        let archive = ResearchArchive(root: store.appendingPathComponent("Research Lab", isDirectory: true))
        let delegate = YuraApplication(storage: storage, router: router, webRoot: URL(fileURLWithPath: arguments[1], isDirectory: true))
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        Task {
            do {
                try await verify(delegate, archive: archive, hold: arguments.last == "--hold-preview")
                app.terminate(nil)
            } catch {
                FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        withExtendedLifetime(delegate) { app.run() }
    }

    private static func verify(_ app: YuraApplication, archive: ResearchArchive, hold: Bool) async throws {
        func js(_ script: String) async throws -> Any? {
            try await app.webView?.evaluateJavaScript(script)
        }
        func wait(_ label: String, seconds: Int = 15, until condition: () async throws -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
            repeat {
                if (try? await condition()) == true { return }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            throw Failure(message: "Timed out: \(label)")
        }
        try await wait("app WebKit bridge") { try await js("typeof window.yuraUpdate === 'function'") as? Bool == true }
        _ = try await js("""
        const previous = window.yuraUpdate;
        window.yuraUpdate = payload => { window.smoke = payload; previous(payload); };
        window.webkit.messageHandlers.yura.postMessage({action:'ready'}); true
        """)
        try await wait("real local 9B inventory") {
            try await js("window.smoke?.engines.some(engine => engine.id==='local' && engine.status==='ready' && engine.models.some(model => model.id.includes('9b')))") as? Bool == true
        }
        app.showChat()
        _ = try await js("Array.from(document.querySelectorAll('nav.views button')).find(x=>x.textContent.trim()==='研究室').click(); true")
        _ = try await js("""
        const model = window.smoke.engines.find(x => x.id === 'local').models.find(x => x.id.includes('9b')).id;
        window.webkit.messageHandlers.yura.postMessage({action:'researchSettings', settings:{
            ...window.smoke.research.settings, mode:'autonomous', trigger:'interval',
            startHour:0, endHour:24, dailyLimit:1, intervalMinutes:1, modelCallsLimit:2,
            minutesLimit:10, networkCallsLimit:0, allowBattery:true, notifications:'pet',
            modelPolicy:'local', localModel:model, studioEnabled:true
        }}); true
        """)
        try await wait("scheduled autonomous studio research", seconds: 300) {
            try await js("""
            window.smoke.research.projects.some(project => ['completed','failed','paused'].includes(project.stage))
            """) as? Bool == true
        }
        guard let project = try archive.load().last, project.stage == .completed,
              let resultAsset = project.assets.first(where: { $0.category == .experiment }),
              let work = project.assets.first(where: { $0.category == .works }),
              project.assets.contains(where: { $0.category == .verification }),
              project.assets.contains(where: { $0.category == .sourceCode && $0.path?.hasSuffix(".js") == true }) else {
            throw Failure(message: (try? archive.load().last?.error) ?? "Missing generated research assets.")
        }
        let result = try JSONDecoder().decode(StudioReport.self, from: Data(archive.artifactText(resultAsset, in: project).utf8))
        guard result.reproducible, result.rootMeanSquareChange > 0, project.selectedPreset == nil else {
            throw Failure(message: "Fixed preset or a control that did not change the outcome.")
        }
        print("PASS native timer, independent model generation, recorded numerical contrast and reproducibility, HTML and source")
        print("STUDY \(project.displayID): \(project.title) | \(work.title)")
        print("RESULT \(result.rootMeanSquareChange) RMS contrast, \(result.elapsedMilliseconds) ms")
        _ = try await js("""
        window.webkit.messageHandlers.yura.postMessage({action:'researchPreview',
          id:'\(project.id.uuidString)',assetId:'\(work.id.uuidString)'}); true
        """)
        func preview() -> WKWebView? {
            NSApp.windows.compactMap { $0.contentView as? WKWebView }.first { $0 !== app.webView }
        }
        try await wait("isolated work opened in a second Mac window") {
            guard let web = preview() else { return false }
            let state = try await web.evaluateJavaScript("Boolean(document.querySelector('canvas')) && typeof window.webkit?.messageHandlers?.yura === 'undefined'")
            return state as? Bool == true
        }
        print("PASS production preview in Mac WebKit without the app bridge")
        if hold {
            print("READY for pointer and control verification")
            try await Task.sleep(for: .seconds(150))
        }
    }
}
