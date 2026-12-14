import AppKit
import WebKit

@main
enum ResearchLabSmoke {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count == 4 else { throw Failure(message: "Pass web bundle, new scratch directory, and backup Actions path.") }
        let web = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let scratch = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let seedWorkspace = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let storage = LocalDataStore(folder: scratch.appendingPathComponent("Application", isDirectory: true))
        try storage.prepare()
        try FileManager.default.copyItem(at: seedWorkspace, to: storage.taskWorkspace.appendingPathComponent("Actions"))
        let router = EngineRouter([OllamaEngine(service: OllamaService())])
        var fixture = LocalData()
        fixture.memories = [.init(text: "局所ルールから生じる予想外の模様に興味がある。", category: .profile, source: "実機試験の合成プロフィール")]
        try storage.write(fixture, to: storage.dataURL)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = YuraApplication(storage: storage, router: router, webRoot: web)
        app.delegate = delegate
        Task { @MainActor in
            do {
                try verifyPresetsAndRules()
                try verifyScheduleForecast()
                try await verifyDurableContinuations(scratch: scratch)
                try await verifyApplication(delegate, storage: storage)
                try await verifyScheduler(scratch: scratch)
                app.terminate(nil)
            } catch {
                FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        withExtendedLifetime(delegate) { app.run() }
    }

    @MainActor
    private final class CheckpointEngine: EngineAdapter {
        let id: EngineID = .local
        var holdResponse = true
        func models() async throws -> [EngineModel] { [.init(id: "fixture:4b", title: "Checkpoint fixture")] }
        func run(prompt _: String, model _: String, onUpdate: @escaping (EngineUpdate) -> Void) async throws -> String {
            onUpdate(.working)
            if holdResponse { try await Task.sleep(for: .seconds(60)) }
            return """
            {"candidates":[{"title":"試験用の規則で見る模様の差","question":"種を変えるとどうなるか。","reason":"保存を試すため。","preset":"cellular","hypothesis":"局所条件に差が出る。","nextQuestion":"更新回数を増やすとどうなるか。"}]}
            """
        }
        func cancel() {}
    }

    @MainActor
    private static func verifyDurableContinuations(scratch: URL) async throws {
        let archive = ResearchArchive(root: scratch.appendingPathComponent("Continuations", isDirectory: true))
        let adapter = CheckpointEngine()
        let router = EngineRouter([adapter])
        await router.refresh(.local)
        let lab = ResearchLab(archive: archive, router: router, preferences: { .init() }, interests: { [] }, canStart: { true })
        lab.load()
        lab.configure(.init(mode: .manual, trigger: .interval, startHour: 0, endHour: 24, intervalMinutes: 1,
                            dailyLimit: 1, minutesLimit: 90, modelCallsLimit: 80, networkCallsLimit: 55, storageMB: 1_024,
                            modelPolicy: "local", localModel: "fixture:4b", notifications: "off"))
        lab.start(id: nil, topic: "中断の実機試験")
        try await wait("model inference begins with a stable saved research ID", limit: 4) {
            lab.state.projects.first?.stage == .planning && lab.state.progress?.engine?.model == "fixture:4b"
        }
        guard let id = lab.state.activeID else { throw Failure(message: "Missing active research ID.") }
        lab.pause()
        guard lab.isBusy, lab.state.settings.mode == .paused else {
            throw Failure(message: "Global scheduling pause must leave an active research interruptible separately.")
        }
        lab.sleepChanged(true)
        try await wait("sleep signal saves a paused checkpoint", limit: 5) { !lab.isBusy }
        guard let stored = try archive.load().first, stored.id == id, stored.stage == .paused,
              stored.checkpoint?.topic == "中断の実機試験", stored.checkpoint?.history.last?.contains("スリープ") == true,
              lab.state.usage.modelCalls == 1, lab.state.usage.runs == 1 else {
            throw Failure(message: "Checkpoint, consumed inference, or run count was lost on interruption.")
        }
        lab.shutdown()
        let reopened = ResearchLab(archive: archive, router: router, preferences: { .init() }, interests: { [] }, canStart: { true })
        reopened.load()
        guard reopened.state.continuations == [id], reopened.state.settings.minutesLimit == 90,
              reopened.state.settings.intervalMinutes == 1, reopened.state.settings.modelCallsLimit == 80,
              reopened.state.settings.storageMB == 1_024, reopened.state.settings.mode == .paused else {
            throw Failure(message: "Checkpoint or expanded settings did not survive a fresh Research Lab instance.")
        }
        adapter.holdResponse = false
        reopened.resume(id)
        try await wait("resume completes the same research even while automatic scheduling is paused", limit: 8) {
            !reopened.isBusy && reopened.state.projects.first?.stage == .completed
        }
        guard reopened.state.projects.count == 1, reopened.state.projects.first?.id == id,
              reopened.state.settings.mode == .paused, reopened.state.usage.runs == 1, reopened.state.usage.modelCalls == 2,
              reopened.state.projects.first?.runMetrics?.modelCalls == 2,
              reopened.state.projects.first?.assets.filter({ $0.category == .works }).count == 1 else {
            throw Failure(message: "Resume duplicated research, changed settings or miscounted the executions.")
        }
        reopened.shutdown()
        print("PASS Freedom persisted bounds and sleep checkpoint, re-opened and resumed same ID with no duplicate run")
    }

    @MainActor
    private static func verifyApplication(_ delegate: YuraApplication, storage: LocalDataStore) async throws {
        func js(_ script: String) async throws -> Any? {
            guard let view = delegate.webView else { return nil }
            return try await view.evaluateJavaScript(script)
        }
        func send(_ expression: String) async throws {
            _ = try await js("window.webkit.messageHandlers.yura.postMessage(\(expression)); true")
        }
        try await wait("WebKit ready", limit: 20) { try await js("typeof window.yuraUpdate === 'function'") as? Bool == true }
        _ = try await js("const update = window.yuraUpdate; window.yuraUpdate = data => { window.smoke = data; update(data); }; true")
        try await send("{action:'ready'}")
        try await wait("Research 001 import and Ollama inventory", limit: 20) {
            try await js("""
            window.smoke?.research?.available === true && window.smoke.research.settings.mode === 'manual'
            && window.smoke.research.projects[0].assets.length >= 9
            && window.smoke.engines.some(x => x.id === 'local' && x.status === 'ready')
            """) as? Bool == true
        }
        delegate.showChat()
        _ = try await js("Array.from(document.querySelectorAll('nav.views button')).find(x=>x.textContent.trim()==='研究室').click(); true")
        try await wait("Research Lab tab", limit: 8) { try await js("Boolean(document.querySelector('section.lab'))") as? Bool == true }
        _ = try await js("Array.from(document.querySelectorAll('section.lab button')).find(x=>x.textContent==='研究を始める').click(); true")
        try await wait("untitled local research completes", limit: 135) {
            try await js("""
            window.smoke.research.projects.length === 2 &&
            ['completed','failed','paused'].includes(window.smoke.research.projects.at(-1).stage)
            """) as? Bool == true
        }
        let root = storage.folder.appendingPathComponent("Research Lab", isDirectory: true)
        let archive = ResearchArchive(root: root)
        let stored = try archive.load()
        guard let project = stored.last, project.stage == .completed, project.id != ResearchArchive.research001ID,
              let plan = project.assets.first(where: { $0.title == "選定理由と計画" }),
              plan.text.contains("qwen"),
              let work = project.assets.first(where: { $0.category == .works }),
              let experiment = project.assets.first(where: { $0.category == .experiment }),
              work.relatedIDs.contains(experiment.id) else { throw Failure(message: stored.last?.error ?? "Real model provenance or output missing.") }
        print("PASS A/B/H local model, independent candidate selection and artifacts: \(project.title) [\(project.selectedPreset ?? "")]")
        guard stored[0].assets.contains(where: { $0.category == .feedback && $0.text.contains("創作の種火") }),
              Set(stored[0].assets.map(\.category)) == Set([.research, .literature, .hypothesis, .experiment, .simulation,
                                                         .works, .questions, .feedback, .connections]),
              let work001 = stored[0].assets.first(where: { $0.category == .works }),
              try archive.artifactText(work001, in: stored[0]).contains("折り跡") else { throw Failure(message: "Original Research 001 evidence or links are missing.") }
        print("PASS D Research 001 originals and all nine linked categories")

        try await send("{action:'researchPreview',id:'\(project.id)',assetId:'\(work.id)'}")
        func preview() -> WKWebView? {
            NSApplication.shared.windows.compactMap { $0.contentView as? WKWebView }.first { $0 !== delegate.webView }
        }
        try await wait("isolated preview rendered in Mac WebKit", limit: 15) {
            guard let web = preview() else { return false }
            return try await web.evaluateJavaScript("Boolean(document.querySelector('#field')) && Boolean(document.querySelector('#result').textContent)") as? Bool == true
        }
        guard let viewer = preview() else { throw Failure(message: "Preview window missing.") }
        let before = try await viewer.evaluateJavaScript("document.querySelector('#field').toDataURL()") as? String
        _ = try await viewer.evaluateJavaScript("""
            const slider = document.querySelector('#parameter');
            slider.value = slider.value !== slider.max ? slider.max : slider.min;
            slider.dispatchEvent(new Event('input')); true
            """)
        try await wait("parameter affects generated canvas", limit: 8) {
            guard let before else { return false }
            return try await viewer.evaluateJavaScript("document.querySelector('#field').toDataURL()") as? String != before
        }
        let bridge = try await viewer.evaluateJavaScript("typeof window.webkit?.messageHandlers?.yura") as? String
        guard bridge == "undefined" else { throw Failure(message: "Unsafe preview bridge.") }
        _ = try await viewer.evaluateJavaScript("document.querySelector('#reset').click(); true")
        try await wait("reset restores the first frame", limit: 8) {
            guard let before else { return false }
            return try await viewer.evaluateJavaScript("document.querySelector('#field').toDataURL()") as? String == before
        }
        print("PASS C native WebKit canvas control, reset and no application bridge")

        try await send("{action:'researchLiterature',id:'\(project.id)',query:'cellular automata rule 90',provider:'crossref'}")
        try await wait("individual approval preview", limit: 8) {
            try await js("window.smoke.research.pending?.destination.startsWith('https://api.crossref.org/')") as? Bool == true
        }
        try await send("{action:'researchApprove',id:'\(UUID())'}")
        try await send("{action:'researchApprove',id:window.smoke.research.pending.id}")
        try await wait("zero communication budget blocks exact approval", limit: 8) {
            try await js("window.smoke.research.usage.networkCalls === 0 && Boolean(window.smoke.research.pending) && window.smoke.research.notice.includes('上限')") as? Bool == true
        }
        let reopened = ResearchLab(archive: archive, router: EngineRouter([]), preferences: { .init() }, interests: { [] }, canStart: { true })
        reopened.load()
        guard let pending = reopened.state.pending, pending.projectID == project.id,
              reopened.state.usage.networkCalls == 0, reopened.state.projects.count == 2 else {
            throw Failure(message: "Approval or artifacts were not durable.")
        }
        try await send("{action:'researchReject',id:window.smoke.research.pending.id}")
        try await wait("reject keeps network count zero", limit: 8) {
            try await js("!window.smoke.research.pending && window.smoke.research.usage.networkCalls === 0") as? Bool == true
        }
        print("PASS G/I approval preview, wrong-ID and zero-budget rejection, state reload without sending")
    }

    @MainActor
    private static func verifyScheduler(scratch: URL) async throws {
        let archive = ResearchArchive(root: scratch.appendingPathComponent("Scheduled", isDirectory: true))
        let lab = ResearchLab(archive: archive, router: EngineRouter([]), preferences: { .init() }, interests: { [] }, canStart: { true })
        lab.load()
        let settings = ResearchSettings(mode: .autonomous, trigger: .interval, startHour: 0, endHour: 24,
                                        dailyLimit: 1, modelCallsLimit: 0, allowBattery: true, notifications: "off")
        lab.configure(settings)
        lab.startMonitoring()
        defer { lab.shutdown() }
        try await wait("native timer starts one autonomous run", limit: 38) {
            lab.state.projects.last?.stage == .completed
        }
        guard lab.state.usage.runs == 1,
              !ResearchSchedule.due(settings, now: Date(), usage: lab.state.usage, lastLaunch: nil, lastCompletion: nil, idleSeconds: 0) else {
            throw Failure(message: "Run limit was not enforced.")
        }
        let recorded = lab.state.projects.count
        lab.start(id: nil, topic: nil)
        guard lab.state.projects.count == recorded && !lab.isBusy else { throw Failure(message: "Second run started over the daily limit.") }
        lab.pause()
        guard lab.state.settings.mode == .paused else { throw Failure(message: "Pause mode not saved.") }
        lab.resume(nil)
        guard lab.state.settings.mode == .autonomous else { throw Failure(message: "Resume mode not restored.") }
        print("PASS E resident timer, opt-in mode, one-run budget, pause and resume")
        let resource = lab.state.resource
        print("Measured macOS CPU \(resource?.cpuPercent.map(String.init) ?? "N/A")%, pressure \(resource?.memoryPressure ?? "N/A"), thermal \(resource?.thermal ?? "N/A"), swap \(resource?.swapMB.map(String.init) ?? "N/A") MiB")
    }

    private static func verifyPresetsAndRules() throws {
        for preset in ResearchPreset.discoverable {
            let measurement = try ResearchStudio.run(preset)
            guard !measurement.observations.isEmpty else { throw Failure(message: "Missing preset result.") }
        }
        var settings = ResearchSettings(mode: .autonomous, trigger: .idle, startHour: 0, endHour: 24)
        var usage = ResearchUsage()
        usage.runs = 0
        let now = Date()
        guard ResearchSchedule.due(settings, now: now, usage: usage, lastLaunch: nil, lastCompletion: nil, idleSeconds: 1_200),
              !ResearchSchedule.due(settings, now: now, usage: usage, lastLaunch: nil, lastCompletion: nil, idleSeconds: 1) else {
            throw Failure(message: "Idle threshold not respected.")
        }
        settings.trigger = .afterCompletion
        guard !ResearchSchedule.due(settings, now: now, usage: usage, lastLaunch: now, lastCompletion: nil, idleSeconds: 1_200) else {
            throw Failure(message: "After-completion scheduler raced an unfinished run.")
        }
        var sample = ResearchResources(cpuPercent: 89, memoryPressure: "normal", thermal: "nominal",
                                       diskFreeMB: 12_000, idleSeconds: 1_200, battery: false, lowPower: false)
        guard sample.blocker(settings, running: true, enforcePower: true) != nil else { throw Failure(message: "CPU guard missing.") }
        sample.cpuPercent = 16
        guard sample.blocker(settings, running: false, enforcePower: true) == nil else { throw Failure(message: "Recovery guard still active.") }
        sample.memoryPressure = "critical"
        guard sample.blocker(settings, running: true, enforcePower: true) != nil else { throw Failure(message: "Memory guard missing.") }
        print("PASS F four deterministic experiment presets and synthetic high-load/recovery decisions")
    }

    private static func verifyScheduleForecast() throws {
        let dates = ISO8601DateFormatter()
        func date(_ text: String) throws -> Date {
            guard let value = dates.date(from: "2026-12-" + text + ":00+09:00") else {
                throw Failure(message: "Invalid forecast test fixture: \(text)")
            }
            return value
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 9 * 3_600)!
        let baseline = try date("05T08:50")
        var settings = ResearchSettings(mode: .autonomous, trigger: .time, startHour: 9, endHour: 18,
                                        timeHour: 8, timeMinute: 55)
        var usage = ResearchUsage(day: calendar.startOfDay(for: baseline))
        func forecast(now: Date? = nil, lastLaunch: Date? = nil, resuming: Bool = false)
            -> ResearchScheduleStatus {
            ResearchSchedule.forecast(settings, now: now ?? baseline, earliest: baseline, usage: usage, lastLaunch: lastLaunch,
                                      lastCompletion: nil, idleSeconds: 0, resuming: resuming, calendar: calendar)
        }
        let opens = try date("05T09:00")
        guard forecast().nextAt == opens, forecast(now: opens).status == .ready else {
            throw Failure(message: "Forecast and due time disagree on the overlap of the scheduled window and activity hours.")
        }
        settings.timeMinute = 0
        guard forecast().status == .waiting, forecast().nextAt == nil else {
            throw Failure(message: "Incompatible activity hours produced an estimated time.")
        }
        settings.trigger = .interval
        usage.runs = 1
        let nextOpen = try date("06T09:00")
        guard forecast().nextAt == nextOpen, forecast().reason.contains("上限"),
              forecast(now: nextOpen).status == .ready else {
            throw Failure(message: "Forecast did not respect the daily limit and next activity window.")
        }
        usage.runs = 0
        settings.trigger = .idle
        guard forecast().status == .waiting, forecast().nextAt == nil,
              forecast().reason.contains("\(settings.idleMinutes)分") else {
            throw Failure(message: "Unmet idle condition produced an unconditional time.")
        }
        settings.trigger = .afterCompletion
        guard forecast(lastLaunch: baseline).status == .waiting, forecast(lastLaunch: baseline).nextAt == nil,
              forecast(now: opens, lastLaunch: baseline, resuming: true).status == .ready else {
            throw Failure(message: "Waiting for completion or resuming a paused run produced the wrong forecast.")
        }
        settings.trigger = .interval
        settings.startHour = 22
        settings.endHour = 6
        let night = try date("05T23:30")
        let afterMidnight = try date("06T02:30")
        guard forecast(now: night, lastLaunch: night).nextAt == afterMidnight else {
            throw Failure(message: "Forecast treated an overnight activity window as closed at midnight.")
        }
        print("PASS forecast for overlapping schedule windows, limits, idle, completion and overnight activity")
    }

    @MainActor
    private static func wait(_ label: String, limit: Double, _ predicate: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(limit)
        while Date() < end {
            if (try? await predicate()) == true { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Failure(message: "Timed out: \(label)")
    }
}
