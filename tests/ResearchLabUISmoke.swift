import AppKit
import WebKit

@main
enum ResearchLabUISmoke {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor
    final class ApprovalFixture: EngineAdapter {
        let id = EngineID.codex
        private(set) var sent = 0

        func models() async throws -> [EngineModel] { [.init(id: "smoke-only", title: "Smoke fixture")] }
        func run(prompt: String, model: String, onUpdate: @escaping (EngineUpdate) -> Void) async throws -> String {
            sent += 1
            throw Failure(message: "The test fixture must never be executed.")
        }
        func cancel() {}
    }

    @MainActor
    static func main() throws {
        let args = CommandLine.arguments
        let reopen = args.count == 4 && args[3] == "--reopen"
        guard args.count == 3 || reopen else {
            throw Failure(message: "Pass the WebKit bundle, an isolated data directory, and optionally --reopen.")
        }
        let home = URL(fileURLWithPath: args[2], isDirectory: true)
        let storage = LocalDataStore(folder: home)
        let archive = ResearchArchive(root: home.appendingPathComponent("Research Lab", isDirectory: true))
        if !reopen {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try storage.prepare()
            try storage.write(LocalData(), to: storage.dataURL)
            try archive.save((1...36).map { index in
                .init(title: "長い一覧を確認する合成研究 \(index)", question: "どこまでスクロールできるか。",
                      stage: .completed, assets: [.init(category: .research, title: "合成研究 \(index)", text: "画面検証だけに使う資料。")])
            })
        }
        let approval = ApprovalFixture()
        let delegate = YuraApplication(storage: storage,
                                       router: EngineRouter([OllamaEngine(service: OllamaService()), approval]),
                                       webRoot: URL(fileURLWithPath: args[1], isDirectory: true))
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        Task { @MainActor in
            do {
                try await verify(delegate, archive: archive, approval: approval, reopen: reopen)
                app.terminate(nil)
            } catch {
                FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        withExtendedLifetime(delegate) { app.run() }
    }

    @MainActor
    private static func verify(_ delegate: YuraApplication, archive: ResearchArchive,
                               approval: ApprovalFixture, reopen: Bool) async throws {
        func js(_ script: String) async throws -> Any? {
            guard let view = delegate.webView else { return nil }
            do {
                return try await view.evaluateJavaScript(script)
            } catch {
                let details = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? error.localizedDescription
                throw Failure(message: "\(script.prefix(120)): \(details)")
            }
        }
        func wait(_ label: String, seconds: Double = 12, _ script: String) async throws {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if (try? await js(script)) as? Bool == true { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw Failure(message: "Timed out: \(label)")
        }
        try await wait("WebKit bundle loaded", "typeof window.yuraUpdate === 'function'")
        _ = try await js("""
        const previous = window.yuraUpdate;
        window.yuraUpdate = data => { window.smoke = data; previous(data); };
        window.webkit.messageHandlers.yura.postMessage({action: 'ready'}); true
        """)
        if reopen {
            try await wait("new app process restores finished study and custom settings", """
            window.smoke?.research?.projects.length === 37 &&
            window.smoke.research.projects.at(-1).stage === 'completed' &&
            window.smoke.research.settings.mode === 'paused' &&
            window.smoke.research.settings.minutesLimit === 90 &&
            window.smoke.research.settings.storageMB === 1024 &&
            window.smoke.research.settings.localModel === 'qwen3.5:4b'
            """)
            print("PASS new macOS app process restored completed research, pause and custom settings")
            return
        }
        try await wait("manual mode and the long archive loaded", """
        window.smoke?.research?.projects.length === 36 && window.smoke.research.settings.mode === 'manual'
        """)
        delegate.showChat()
        _ = try await js("Array.from(document.querySelectorAll('nav.views button')).find(x=>x.textContent.trim()==='研究室').click(); true")
        for size in [NSSize(width: 350, height: 465), NSSize(width: 926, height: 706)] {
            delegate.webView.window?.setContentSize(size)
            try await wait("viewport and top controls at \(size)", """
            (() => {
              const view = document.querySelector('.lab-viewport');
              const settings = document.querySelector('.lab-settings');
              const archive = document.querySelector('.lab-projects');
              return view && settings && archive && view.clientHeight > 100 &&
                getComputedStyle(view).overflowY === 'auto' && view.scrollHeight > view.clientHeight &&
                settings.getBoundingClientRect().top < view.getBoundingClientRect().bottom &&
                Boolean(settings.compareDocumentPosition(archive) & Node.DOCUMENT_POSITION_FOLLOWING);
            })()
            """)
            _ = try await js("""
            document.querySelector('.lab-history').parentElement.scrollIntoView({ block: 'end' }); true
            """)
            try await wait("last part of the research view can be scrolled into view", """
            (() => {
              const view = document.querySelector('.lab-viewport');
              const history = document.querySelector('.lab-history').parentElement.getBoundingClientRect();
              return view.scrollTop > 100 && history.top < view.getBoundingClientRect().bottom &&
                document.scrollingElement.scrollTop === 0;
            })()
            """)
            _ = try await js("document.querySelector('.lab-viewport').scrollTop = 0; true")
            try await wait("return to the top", "document.querySelector('.lab-viewport').scrollTop === 0")
        }
        print("PASS research scroll at 350×465 and 926×706 with 36 archived studies")

        _ = try await js("""
        window.chooseMode = (value) => document.querySelector('input[name=research-mode][value=' + value + ']').click();
        window.researchField = (label) => Array.from(document.querySelectorAll('.lab-settings label'))
          .find(element => Array.from(element.childNodes).some(node =>
              node.nodeType === Node.TEXT_NODE && node.textContent.trim() === label
          ))?.querySelector('input,select');
        window.setResearchField = (label, value) => {
          const field = window.researchField(label);
          if (!field) throw Error('Missing setting ' + label);
          if (field.type === 'checkbox') {
            if (field.checked !== value) field.click();
          } else {
            const prototype = field.tagName === 'SELECT' ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
            Object.getOwnPropertyDescriptor(prototype, 'value').set.call(field, String(value));
            field.dispatchEvent(new Event(field.tagName === 'SELECT' ? 'change' : 'input', {bubbles:true}));
          }
        };
        window.saveResearch = () => document.querySelector('.lab-settings-save button').click(); true
        """)
        _ = try await js("window.chooseMode('assisted'); true")
        try await wait("previous mode stays visible before saving", """
        document.querySelector('input[value=assisted]').checked &&
        document.querySelector('[data-lab-mode]').textContent === '手動'
        """)
        _ = try await js("window.saveResearch(); true")
        try await wait("assisted mode persisted and separate activity", """
        window.smoke.research.settings.mode === 'assisted' &&
        document.querySelector('[data-lab-mode]').textContent === '支援' &&
        document.querySelector('[data-lab-activity]').textContent === '待機中'
        """)
        _ = try await js("""
        document.querySelector('#lab-engine-settings').open = true;
        window.setResearchField('研究に使うエンジン', 'codex'); true
        """)
        try await wait("approval fixture model can be selected", """
        Array.from(window.researchField('研究用モデル')?.options ?? []).some(option => option.value === 'smoke-only')
        """)
        _ = try await js("window.setResearchField('研究用モデル', 'smoke-only'); true")
        _ = try await js("window.saveResearch(); true")
        try await wait("Codex settings do not initiate a model call", """
        window.smoke.research.settings.modelPolicy === 'codex' &&
        window.smoke.research.settings.codexModel === 'smoke-only' &&
        !window.smoke.research.modelApproval
        """)
        _ = try await js("""
        Array.from(document.querySelectorAll('.lab-now button')).find(button => button.textContent === '候補を探す').click(); true
        """)
        try await wait("exact private preview before any external transport", """
        (() => {
          const proposal = window.smoke.research.modelApproval;
          const card = document.querySelector('[aria-label="Codexへの送信承認"]');
          return proposal?.model === 'smoke-only' && proposal.request.length > 0 &&
            card?.querySelector('pre')?.textContent === proposal.request &&
            document.querySelector('[data-lab-activity]').textContent === '承認待ち';
        })()
        """)
        guard approval.sent == 0 else { throw Failure(message: "External transport ran before approving.") }
        _ = try await js("""
        Array.from(document.querySelectorAll('[aria-label="Codexへの送信承認"] button'))
          .find(button => button.textContent === '拒否する').click(); true
        """)
        try await wait("rejection removes the preview without dispatch", """
        !window.smoke.research.running && !window.smoke.research.modelApproval
        """)
        guard approval.sent == 0 else { throw Failure(message: "External transport ran after rejection.") }
        print("PASS exact Codex GUI preview and rejection with no dispatched request (simulated adapter)")
        _ = try await js("window.chooseMode('paused'); true")
        _ = try await js("window.saveResearch(); true")
        try await wait("paused mode saved", "window.smoke.research.settings.mode === 'paused'")
        _ = try await js("""
        document.querySelector('#lab-engine-settings').open = true;
        window.setResearchField('研究に使うエンジン', 'opencode'); true
        """)
        _ = try await js("window.setResearchField('発見時の通知', 'off'); true")
        _ = try await js("window.saveResearch(); true")
        try await wait("engine and notification settings saved", """
        window.smoke.research.settings.modelPolicy === 'opencode' &&
        window.smoke.research.settings.notifications === 'off'
        """)
        _ = try await js("""
        document.querySelector('#lab-schedule-settings').open = true;
        window.setResearchField('自律研究の開始条件', 'interval'); true
        """)
        try await wait("expanded ranges shown next to each control", """
        (() => {
          const labels = ['一回の研究時間（分）', '一日のモデル呼び出し', '研究アーカイブ容量（MiB）'];
          return labels.every((label, index) => {
            const field = window.researchField(label);
            const range = field?.parentElement?.querySelector('.lab-number-range');
            return Number(field?.max) > [15, 12, 512][index] && range?.textContent.includes('〜');
          });
        })()
        """)
        _ = try await js("window.setResearchField('活動プリセット', 'standard'); true")
        try await wait("preset preview and unchanged configured values", """
        window.researchField('一回の研究時間（分）').value === '60' &&
        window.researchField('一日のモデル呼び出し').value === '60' &&
        window.researchField('一日の研究件数').value === '5' &&
        window.smoke.research.settings.minutesLimit !== 60
        """)
        _ = try await js("window.saveResearch(); true")
        try await wait("standard preset settings saved", """
        window.smoke.research.settings.minutesLimit === 60 &&
        window.smoke.research.settings.modelCallsLimit === 60 &&
        window.smoke.research.settings.mode === 'paused' &&
        window.smoke.research.settings.networkCallsLimit === 0 &&
        document.querySelector('[data-lab-active-preset]').textContent === '通常研究'
        """)
        _ = try await js("window.setResearchField('一回の研究時間（分）', 90); true")
        _ = try await js("window.setResearchField('一日のモデル呼び出し', 80); true")
        _ = try await js("window.setResearchField('研究アーカイブ容量（MiB）', 1024); true")
        _ = try await js("window.setResearchField('活動開始（時）', 0); true")
        _ = try await js("window.setResearchField('活動終了（時）', 24); true")
        _ = try await js("window.setResearchField('最短の間隔（分）', 1); true")
        _ = try await js("window.setResearchField('一日の研究件数', 1); true")
        _ = try await js("window.setResearchField('バッテリー駆動時の自律研究を許可', true); true")
        _ = try await js("window.setResearchField('研究に使うエンジン', 'local'); true")
        try await wait("local model inventory is reflected in the study settings", """
        Array.from(window.researchField('研究用モデル')?.options ?? []).some(option => option.value === 'qwen3.5:4b')
        """)
        _ = try await js("window.setResearchField('研究用モデル', 'qwen3.5:4b'); true")
        _ = try await js("window.chooseMode('autonomous'); true")
        try await wait("opt-in button visible before saving", """
        document.querySelector('.lab-settings-save button').textContent.includes('自律研究を許可') &&
        window.smoke.research.settings.mode === 'paused'
        """)
        _ = try await js("window.saveResearch(); true")
        try await wait("autonomous schedule and status visible", """
        window.smoke.research.settings.mode === 'autonomous' && window.smoke.research.settings.trigger === 'interval' &&
        window.smoke.research.settings.startHour === 0 && window.smoke.research.settings.endHour === 24 &&
        window.smoke.research.settings.allowBattery === true &&
        window.smoke.research.settings.localModel === 'qwen3.5:4b' &&
        (window.smoke.research.schedule?.nextAt != null || window.smoke.research.schedule?.status === 'ready') &&
        document.querySelector('[data-lab-mode]').textContent === '自律' &&
        document.querySelector('[data-lab-active-preset]').textContent === 'カスタム' &&
        document.querySelector('[data-lab-schedule]').textContent.trim().length > 0
        """)
        let journal = archive.root.appendingPathComponent("lab-state.json")
        guard let stored = try JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [String: Any],
              let settings = stored["settings"] as? [String: Any],
              settings["mode"] as? String == "autonomous", settings["notifications"] as? String == "off",
              settings["modelPolicy"] as? String == "local", settings["localModel"] as? String == "qwen3.5:4b",
              settings["trigger"] as? String == "interval", settings["minutesLimit"] as? Int == 90,
              settings["modelCallsLimit"] as? Int == 80, settings["storageMB"] as? Int == 1024,
              settings["intervalMinutes"] as? Int == 1 else {
            throw Failure(message: "Activity settings did not persist to disk.")
        }
        print("PASS preset, visible ranges, custom limits above v0.4.1, 24-hour window, pinned Ollama model and persisted settings")

        try await wait("resident Mac timer starts and completes a single autonomous study", seconds: 115, """
        window.smoke.research.usage.runs === 1 && window.smoke.research.projects.length === 37 &&
        window.smoke.research.projects.at(-1).stage === 'completed'
        """)
        try await wait("daily limit reason shown after completion", """
        window.smoke.research.schedule.reason.includes('上限') &&
        document.querySelector('.lab-status-schedule').textContent.includes('上限')
        """)
        print("PASS autonomous run started from the saved UI settings, then the daily stop reason appeared")
        _ = try await js("window.webkit.messageHandlers.yura.postMessage({action:'researchPause'}); true")
        try await wait("global autonomous pause saved", "window.smoke.research.settings.mode === 'paused'")
    }
}
