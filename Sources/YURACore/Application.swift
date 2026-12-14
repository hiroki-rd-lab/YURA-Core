import AppKit
import CryptoKit
import Network
import ServiceManagement
import UniformTypeIdentifiers
import WebKit

@MainActor
final class YuraApplication: NSObject, NSApplicationDelegate, NSWindowDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    private let storage: LocalDataStore
    private let router: EngineRouter
    private let webRoot: URL
    private var data = LocalData()
    private var storageAvailable = false
    private var summary: String?
    private let networkMonitor = NWPathMonitor()
    private var networkPath: NetworkPathState = .checking
    private var notice = ""
    private var exportLocation: String?
    private var submissionReceipt: SubmissionReceipt?
    private var pendingApproval: PreparedSubmission?
    private var transferDraft: (id: UUID, package: IdentityTransfer)?
    private var transferPreview: TransferPreview?
    private var contextPreview: ContextPreview?
    private var inspectedContexts: [ContextPreview] = []
    private var petState: PetState = .idle
    private var activeTaskID: UUID?
    private var cancelledTaskID: UUID?
    private var pendingPrompts: [UUID: ExecutionContext] = [:]
    private var webReady = false
    private var lastUpdate = Date.distantPast
    private var preferredPetOrigin: NSPoint?

    private let defaults = UserDefaults(suiteName: CoreConfig.bundleIdentifier) ?? .standard
    private let voice = VoiceController()
    private var voiceFocusRevision = 0
    private lazy var voiceSettings: VoiceSettings = {
        guard let encoded = defaults.data(forKey: "voiceSettings"),
              let saved = try? JSONDecoder().decode(VoiceSettings.self, from: encoded) else { return .init() }
        return saved
    }()
    private lazy var actions = ActionCoordinator(
        root: storage.taskWorkspace.appendingPathComponent("Actions", isDirectory: true),
        journalURL: storage.folder.appendingPathComponent("actions-v1.json"),
        router: router,
        preferences: { [weak self] in self?.data.preferences ?? .init() },
        memory: { [weak self] call, id in
            guard let self else { throw ActionError.unavailable }
            return try self.runMemoryAction(call, id: id)
        }
    )

    private let labPreview = ResearchPreview()
    private var previewTask: Task<Void, Never>?
    private var studioSourceWindow: NSWindow?
    private var researchDiscoveryAt = Date.distantPast
    private var researchFocus = 0
    private lazy var collective = CollectiveRuntime(folder: storage.folder.appendingPathComponent("Collective", isDirectory: true))
    private lazy var evolutionFolder = storage.folder.appendingPathComponent("Evolution", isDirectory: true)
    private lazy var evolutionGate = EvolutionGate(folder: evolutionFolder)
    private lazy var evolutionLearning = EvolutionLearning(folder: evolutionFolder)
    private lazy var evolutionCapabilities = EvolutionCapabilities(folder: evolutionFolder)
    private lazy var evolutionLedger = EvolutionTaskLedger(folder: evolutionFolder)
    private var evolutionVisible = false
    private var evolutionNotice = ""
    private var evolutionActivity: String?
    private var evolutionTimer: Task<Void, Never>?
    private lazy var lab = ResearchLab(
        archive: ResearchArchive(root: storage.folder.appendingPathComponent("Research Lab", isDirectory: true),
                                 importWorkspace: actions.workspace.root),
        router: router,
        preferences: { [weak self] in self?.data.preferences ?? .init() },
        interests: { [weak self] in
            guard let self else { return CoreConfig.current.researchInterests }
            let memoryInterests = self.data.memories.filter { $0.category == .profile }
                .filter { $0.transfer?.evidence != .example }
                .prefix(8).map(\.text)
            return memoryInterests.isEmpty ? CoreConfig.current.researchInterests : memoryInterests
        },
        canStart: { [weak self] in
            guard let self else { return false }
            return self.storageAvailable && !self.evolutionGate.state.stopped && self.activeTaskID == nil && !self.actions.isBusy &&
                !self.actions.jobs.contains { $0.status == .queued }
        }
    )

    private var statusItem: NSStatusItem!
    private var chatWindow: NSWindow!
    private var companionPanel: CompanionPanel!
    private var companionView: CompanionView!
    private(set) var webView: WKWebView!

    init(storage: LocalDataStore, router: EngineRouter, webRoot: URL) {
        self.storage = storage
        self.router = router
        self.webRoot = webRoot
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let existing = FileManager.default.fileExists(atPath: storage.dataURL.path)
        do {
            try storage.prepare()
            if existing { data = try storage.read(from: storage.dataURL) }
            if !existing || data.version != LocalData.version || data.tasks.contains(where: { $0.status.isPending }) {
                data.version = LocalData.version
                data.interruptPendingTasks()
                try storage.write(data, to: storage.dataURL)
            }
            summary = MemoryContext.localSummary(data.tasks)
            storageAvailable = true
        } catch {
            notice = "ローカルデータを開けません。データフォルダを確認してください。"
        }
        if storageAvailable { actions.load() }
        actions.onChange = { [weak self] in self?.updateActivity() }
        actions.onIdle = { [weak self] in
            self?.runNext()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(8.1))
                self?.updateActivity()
            }
        }
        if storageAvailable {
            do { try collective.load() } catch { collective.note(error) }
            lab.collective = collective
            lab.load()
            loadEvolution()
        }
        collective.onChange = { [weak self] in self?.updateActivity() }
        lab.onChange = { [weak self] in self?.updateActivity() }
        lab.onIdle = { [weak self] in self?.runNext() }
        lab.onDiscovery = { [weak self] title, policy in self?.researchDiscovered(title, policy: policy) }
        lab.startMonitoring()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(researchWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(researchDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        voice.onChange = { [weak self] in self?.updateActivity() }
        configureMainMenu()
        configureStatusMenu()
        configureChat()
        configureCompanion()
        showCompanion()
        if CommandLine.arguments.contains("--research") { showResearch() }
        else if !existing || CommandLine.arguments.contains("--show") { showChat() }
        if let argument = CommandLine.arguments.firstIndex(of: "--transfer-preview"),
           CommandLine.arguments.indices.contains(argument + 1) {
            loadImport(URL(fileURLWithPath: CommandLine.arguments[argument + 1]), transferOnly: true)
        }
        if let argument = CommandLine.arguments.firstIndex(of: "--memory-review"),
           CommandLine.arguments.indices.contains(argument + 1) {
            stageMemoryReview(URL(fileURLWithPath: CommandLine.arguments[argument + 1]))
        }
        if !evolutionGate.state.stopped { refreshConnections() }
        observeNetworkPath()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showChat()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        evolutionTimer?.cancel()
        companionView?.setAnimating(false)
        lab.shutdown()
        previewTask?.cancel()
        labPreview.close()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        actions.shutdown()
        voice.cancelInput()
        voice.stopSpeaking()
        networkMonitor.cancel()
        router.cancel()
        if storageAvailable && data.tasks.contains(where: { $0.status.isPending }) {
            data.interruptPendingTasks()
            try? storage.write(data, to: storage.dataURL)
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        pushState()
    }

    private func configureMainMenu() {
        let menu = NSMenu()
        let applicationItem = NSMenuItem()
        let appName = CoreConfig.current.assistantName
        let applicationMenu = NSMenu(title: appName)
        addItem("\(appName) を終了", #selector(quit), key: "q", to: applicationMenu)
        applicationItem.submenu = applicationMenu
        menu.addItem(applicationItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        menu.addItem(editItem)
        NSApp.mainMenu = menu
    }

    private func configureStatusMenu() {
        let appName = CoreConfig.current.assistantName
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let button = statusItem.button
        button?.title = appName
        button?.toolTip = appName
        let menu = NSMenu()
        addItem("\(appName) を開く", #selector(showChat), to: menu)
        addItem("研究室を開く", #selector(showResearch), to: menu)
        addItem("音声入力", #selector(startVoiceFromPet), to: menu)
        addItem("読み上げを停止", #selector(stopVoicePlayback), to: menu)
        addItem("アシスタント表示を切り替える", #selector(toggleCompanion), to: menu)
        menu.addItem(.separator())
        addItem("\(appName) を終了", #selector(quit), key: "q", to: menu)
        statusItem.menu = menu
    }

    private func addItem(_ title: String, _ action: Selector, key: String = "", to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func configureChat() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.add(self, name: "yura")
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.underPageBackgroundColor = NSColor(srgbRed: 0.09, green: 0.078, blue: 0.071, alpha: 1)
        let size = NSRect(x: 0, y: 0, width: 512, height: 720)
        chatWindow = NSWindow(contentRect: size, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        chatWindow.title = CoreConfig.current.assistantName
        chatWindow.delegate = self
        chatWindow.minSize = NSSize(width: 350, height: 465)
        chatWindow.isReleasedWhenClosed = false
        chatWindow.isExcludedFromWindowsMenu = true
        chatWindow.tabbingMode = .disallowed
        chatWindow.appearance = NSAppearance(named: .darkAqua)
        chatWindow.backgroundColor = NSColor(srgbRed: 0.09, green: 0.078, blue: 0.071, alpha: 1)
        chatWindow.contentView = webView
        chatWindow.center()
        chatWindow.setFrameAutosaveName("YURACoreConversation")
        chatWindow.setFrameUsingName("YURACoreConversation")
        webView.loadFileURL(webRoot.appendingPathComponent("index.html"), allowingReadAccessTo: webRoot)
    }

    private func configureCompanion() {
        let size = NSSize(width: 98, height: 88)
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 840, height: 720)
        let saved = defaults.dictionary(forKey: "companionPosition")
        let defaultOrigin = NSPoint(x: screenFrame.maxX - size.width - 20, y: screenFrame.minY + 70)
        let origin = NSPoint(x: saved?["x"] as? Double ?? defaultOrigin.x, y: saved?["y"] as? Double ?? defaultOrigin.y)
        preferredPetOrigin = origin
        let rect = NSRect(origin: CompanionView.visibleOrigin(origin, size: size), size: size)
        companionPanel = CompanionPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        companionPanel.backgroundColor = .clear
        companionPanel.isOpaque = false
        companionPanel.hasShadow = false
        companionPanel.hidesOnDeactivate = false
        companionPanel.isFloatingPanel = true
        companionPanel.level = .floating
        companionPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        companionPanel.title = CoreConfig.current.assistantName
        companionPanel.setAccessibilityLabel("\(CoreConfig.current.assistantName) desktop companion")
        companionView = CompanionView(frame: NSRect(origin: .zero, size: size))
        companionView.assistantName = CoreConfig.current.assistantName
        companionView.openChat = { [weak self] in
            guard let self else { return }
            if self.chatWindow.isVisible && self.chatWindow.isKeyWindow {
                self.hideChat()
            } else {
                self.showChat()
            }
        }
        companionView.moved = { [weak self] origin in
            self?.defaults.set(["x": origin.x, "y": origin.y], forKey: "companionPosition")
            self?.preferredPetOrigin = origin
            self?.positionCompanion()
        }
        companionView.startVoice = { [weak self] in self?.startVoiceFromPet() }
        companionPanel.contentView = companionView
    }

    @objc func showChat() {
        guard let chatWindow else { return }
        NSApp.activate(ignoringOtherApps: true)
        chatWindow.makeKeyAndOrderFront(nil)
        positionCompanion()
        pushState()
    }

    private func hideChat() {
        chatWindow.orderOut(nil)
        positionCompanion(avoidChat: false)
    }

    func windowDidMove(_ notification: Notification) { positionCompanion() }
    func windowDidResize(_ notification: Notification) { positionCompanion() }
    func windowDidEnterFullScreen(_ notification: Notification) { positionCompanion() }
    func windowDidExitFullScreen(_ notification: Notification) { positionCompanion() }
    func windowDidChangeScreen(_ notification: Notification) { positionCompanion() }
    func windowWillClose(_ notification: Notification) { positionCompanion(avoidChat: false) }

    private func positionCompanion(avoidChat: Bool = true) {
        guard let companionPanel, let preferredPetOrigin else { return }
        let size = companionPanel.frame.size
        let origin = CompanionView.visibleOrigin(preferredPetOrigin, size: size)
        guard avoidChat, let chatWindow, let screen = chatWindow.screen, chatWindow.isVisible else {
            companionPanel.setFrameOrigin(origin)
            return
        }

        let chat = chatWindow.frame
        let screenFrame = screen.visibleFrame
        let pet = NSRect(origin: origin, size: size)
        let inputWidth = min(chat.width, 886)
        let inputArea = NSRect(x: chat.midX - inputWidth / 2, y: chat.minY, width: inputWidth, height: min(chat.height, 360))
        guard pet.intersects(inputArea) else {
            companionPanel.setFrameOrigin(origin)
            return
        }

        let right = chat.maxX + 8
        let left = chat.minX - size.width - 8
        let alternative: NSPoint
        if right + size.width <= screenFrame.maxX {
            alternative = NSPoint(x: right, y: origin.y)
        } else if left >= screenFrame.minX {
            alternative = NSPoint(x: left, y: origin.y)
        } else {
            alternative = NSPoint(x: screenFrame.maxX - size.width - 8, y: screenFrame.maxY - size.height - 40)
        }
        companionPanel.setFrameOrigin(CompanionView.visibleOrigin(alternative, size: size))
    }

    private func showCompanion() {
        positionCompanion()
        companionPanel.orderFrontRegardless()
        companionView.setAnimating(true)
    }

    @objc private func toggleCompanion() {
        if companionPanel.isVisible {
            companionView.setAnimating(false)
            companionPanel.orderOut(nil)
        } else {
            showCompanion()
        }
    }

    private func refreshConnections(_ requested: EngineID? = nil) {
        for id in requested.map({ [$0] }) ?? EngineID.allCases {
            Task {
                await router.refresh(id)
                pushState()
            }
        }
    }

    private func observeNetworkPath() {
        networkMonitor.pathUpdateHandler = { [weak self] path in
            let status: NetworkPathState
            switch path.status {
            case .satisfied: status = .available
            case .unsatisfied: status = .unavailable
            case .requiresConnection: status = .requiresConnection
            @unknown default: status = .checking
            }
            Task { @MainActor in
                guard let self, self.networkPath != status else { return }
                self.networkPath = status
                self.pushState()
            }
        }
        networkMonitor.start(queue: DispatchQueue(label: "org.yuracore.desktop.network-path"))
    }

    private func runtimeState(for target: EngineTarget?) -> SelfModel {
        let engine = target?.engine ?? data.preferences.engine.manualEngine
        let inventory = router.inventory
        let status = inventory.first { $0.id == engine }
        let checking = status?.status == .checking || (engine == nil && inventory.contains { $0.status == .checking })
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return SelfModel(
            appVersion: version ?? "不明", engine: engine,
            model: target?.model ?? engine.flatMap { data.preferences.models[$0.rawValue] },
            connection: target != nil ? (status?.status ?? .unavailable) : (checking ? .checking : .unavailable),
            networkPath: networkPath,
            networkScope: engine.map { $0.external ? .approvedExternal : .loopback } ?? .none,
            storageAvailable: storageAvailable, directFileTools: actions.available, researchLabAvailable: lab.state.available,
            localVoiceInput: voice.state.supportsOnDeviceJapanese, localSpeech: voice.state.voices.contains { $0.language.hasPrefix("ja") }
        )
    }

    private func saveEnginePreferences(_ body: [String: Any]) {
        guard let value = body["engine"] as? String, let engine = EngineChoice(rawValue: value) else { return }
        let requested = body["models"] as? [String: String] ?? [:]
        let models = requested.filter { key, value in
            EngineID(rawValue: key) != nil && !value.isEmpty && value.utf8.count <= 250
        }
        persist {
            $0.preferences = EnginePreferences(engine: engine, models: models, autoExternal: body["autoExternal"] as? Bool == true)
        }
    }

    private func prepareSend(_ body: [String: Any], submissionID: String) {
        guard submissionID != submissionReceipt?.id, submissionID != pendingApproval?.submissionID else { return }
        guard pendingApproval == nil else {
            reject(submissionID, message: "確認中の送信を先に完了してください。")
            return
        }
        guard let rawPrompt = body["prompt"] as? String else {
            reject(submissionID, message: "メッセージを入力してください。")
            return
        }
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, prompt.utf8.count <= 64_000 else {
            reject(submissionID, message: "入力の長さを確認してください。")
            return
        }
        let kind = (body["kind"] as? String).flatMap(RequestKind.init(rawValue:)) ?? .chat
        let target: EngineTarget
        do {
            target = try router.target(for: kind, preferences: data.preferences)
        } catch {
            reject(submissionID, message: error.localizedDescription)
            return
        }

        let includeMemory = body["includeMemory"] as? Bool == true
        let includePersonality = body["includePersonality"] as? Bool == true
        let includeHistory = body["includeHistory"] as? Bool == true
        let snapshot = data
        let selfModel = runtimeState(for: target)
        let makePlan: (Set<UUID>) -> MemoryContext.Plan = { ids in
            MemoryContext.plan(prompt, kind: kind, data: snapshot, includePersonality: includePersonality,
                               includeMemory: includeMemory, includeHistory: includeHistory,
                               selfModel: selfModel, target: target, oneTimeMemoryIDs: ids)
        }
        let plan = makePlan([])
        guard let enginePrompt = plan.payload, enginePrompt.utf8.count <= 192_000 else {
            reject(submissionID, message: "送信内容が長すぎます。入力を短くするか、添える項目を減らしてください。")
            return
        }
        do { try EvolutionInputGuard.check(enginePrompt) }
        catch { reject(submissionID, message: error.localizedDescription); return }
        var task = YuraTask(prompt: prompt, includeMemory: includeMemory, engine: target.engine, model: target.model, kind: kind)
        task.verifiedFacts = plan.request.verifiedSystemState?.turnFacts
        task.localTransferHistory = !target.engine.external && data.hasIdentityTransfer
        if SelfModel.requestsMemoryRegistration(prompt) {
            task.verifiedFacts?.insert("この依頼から永続記憶への登録は行っていません。", at: 0)
        }
        let execution = ExecutionContext(payload: enginePrompt, trace: plan.trace,
                                         reflection: .init(request: plan.request, sources: plan.sources, target: target))
        let submission = PreparedSubmission(submissionID: submissionID, task: task, execution: execution,
                                            memoryChoices: plan.choices, automaticMemory: includeMemory,
                                            rebuild: target.engine.external ? makePlan : nil)
        if target.engine.external {
            pendingApproval = submission
            notice = ""
            pushState()
        } else {
            enqueue(submission)
        }
    }

    private func updateApprovalMemories(_ body: [String: Any]) {
        guard var current = pendingApproval,
              let raw = body["id"] as? String, UUID(uuidString: raw) == current.id else { return }
        guard current.expiresAt > Date() else {
            pendingApproval = nil
            reject(current.submissionID, message: "送信確認の有効期限が切れました。もう一度送信してください。")
            return
        }
        guard
              let rawChoices = body["memoryIds"] as? [String], rawChoices.count <= 8,
              let rebuild = current.rebuild else { return }
        let ids = Set(rawChoices.compactMap(UUID.init(uuidString:)))
        guard ids.count == rawChoices.count, ids.isSubset(of: Set(current.memoryChoices.map(\.id))) else { return }
        let plan = rebuild(ids)
        guard let payload = plan.payload, payload.utf8.count <= 192_000 else {
            notice = "送信内容が長すぎます。選択した記憶を減らしてください。"
            pushState()
            return
        }
        do { try EvolutionInputGuard.check(payload) }
        catch { notice = error.localizedDescription; pushState(); return }
        current.id = UUID()
        current.selectedMemoryIDs = ids
        current.execution = .init(payload: payload, trace: plan.trace,
                                  reflection: .init(request: plan.request, sources: plan.sources,
                                                   target: current.execution.reflection.target))
        current.task.includeMemory = current.automaticMemory || !ids.isEmpty
        current.task.localTransferHistory = !ids.isEmpty
        pendingApproval = current
        notice = ""
        pushState()
    }

    private func resolveApproval(_ id: UUID, confirmed: Bool) {
        guard var pendingApproval, pendingApproval.id == id else { return }
        self.pendingApproval = nil
        if confirmed {
            if pendingApproval.expiresAt > Date() {
                pendingApproval.execution.trace.approvalState = "approved"
                enqueue(pendingApproval)
            } else {
                reject(pendingApproval.submissionID, message: "送信確認の有効期限が切れました。もう一度送信してください。")
            }
        } else {
            reject(pendingApproval.submissionID, message: "")
        }
    }

    private func reject(_ id: String, message: String) {
        submissionReceipt = SubmissionReceipt(id: id, accepted: false)
        notice = message
        pushState()
    }

    private func enqueue(_ submission: PreparedSubmission) {
        let accepted = persist { $0.tasks.append(submission.task) }
        submissionReceipt = SubmissionReceipt(id: submission.submissionID, accepted: accepted)
        if accepted {
            pendingPrompts[submission.task.id] = submission.execution
            lab.yieldToUser()
            runNext()
        }
        pushState()
    }

    private func runNext() {
        guard !evolutionGate.state.stopped, activeTaskID == nil, storageAvailable, !actions.isBusy, !lab.isBusy else { return }
        guard let task = data.tasks.first(where: { $0.status == .queued && pendingPrompts[$0.id] != nil }),
              let execution = pendingPrompts[task.id] else {
            actions.advance()
            return
        }
        activeTaskID = task.id
        setPet(.thinking)
        guard persist({ candidate in
            guard let index = candidate.tasks.firstIndex(where: { $0.id == task.id }) else { return }
            candidate.tasks[index].status = .running
            candidate.tasks[index].activity = "\(task.engine.title) の応答を待っています…"
        }) else {
            activeTaskID = nil
            setPet(.attention)
            pushState()
            return
        }

        pendingPrompts.removeValue(forKey: task.id)
        Task { [self] in
            if cancelledTaskID == task.id {
                finish(task.id, response: nil, error: nil)
                return
            }
            do {
                let target = EngineTarget(engine: task.engine, model: task.model)
                inspectedContexts.append(.init(id: task.id, engine: task.engine, model: task.model,
                                               payload: execution.payload, memoryTrace: execution.trace))
                if inspectedContexts.count > 16 { inspectedContexts.removeFirst() }
                pushState()
                let result = try await router.run(target, prompt: execution.payload) { [weak self] update in
                    self?.record(update, for: task.id, showDraft: !execution.reflection.holdDraft)
                }
                if cancelledTaskID == task.id {
                    finish(task.id, response: nil, error: nil)
                    return
                }
                if ResponseReflection.willReview(result, context: execution.reflection),
                   let index = data.tasks.firstIndex(where: { $0.id == task.id }) {
                    data.tasks[index].response = ""
                    data.tasks[index].activity = "記録と回答を照合しています…"
                    data.tasks[index].reflection = .init(status: .checking)
                    pushState()
                }
                let reviewed = await ResponseReflection.evaluate(result, context: execution.reflection) { prompt in
                    guard self.cancelledTaskID != task.id else { throw CancellationError() }
                    return try await self.router.run(target, prompt: prompt, timeout: .seconds(25)) { _ in }
                }
                finish(task.id, response: reviewed.answer, error: nil, sources: execution.reflection.sources,
                       reflection: reviewed.report)
            } catch {
                finish(task.id, response: nil, error: error)
            }
        }
    }

    private func record(_ update: EngineUpdate, for id: UUID, showDraft: Bool) {
        guard id == activeTaskID, id != cancelledTaskID,
              let index = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        setPet(.working)
        switch update {
        case .working:
            data.tasks[index].activity = "\(data.tasks[index].engine.title) が処理しています…"
            pushState()
        case .model(let model):
            data.tasks[index].model = model
            pushState()
        case .response(let partial):
            if !partial.isEmpty { markMemoryDelivered(id) }
            data.tasks[index].activity = "応答を受信しています…"
            if showDraft { data.tasks[index].response = partial }
            if Date().timeIntervalSince(lastUpdate) >= 0.075 { pushState() }
        }
    }

    private func markMemoryDelivered(_ id: UUID) {
        guard let index = inspectedContexts.firstIndex(where: { $0.id == id }) else { return }
        inspectedContexts[index].memoryTrace.sentIds = inspectedContexts[index].memoryTrace.includedIds
    }

    private func finish(_ id: UUID, response: String?, error: Error?, sources: [MemorySource] = [],
                        reflection: ReflectionReport? = nil) {
        guard id == activeTaskID, let index = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        let cancelled = id == cancelledTaskID
        activeTaskID = nil
        cancelledTaskID = nil
        if cancelled {
            data.tasks[index].reflection = nil
            data.tasks[index].status = .cancelled
            data.tasks[index].activity = "停止しました。"
            setPet(.idle)
        } else if let response {
            data.tasks[index].reflection = reflection
            markMemoryDelivered(id)
            if !sources.isEmpty { data.tasks[index].sentMemoryIds = sources.map(\.id) }
            let grounding = MemoryGrounding.resolve(response, against: sources)
            if !grounding.sources.isEmpty { data.tasks[index].memorySources = grounding.sources }
            if grounding.unknown > 0 { data.tasks[index].invalidCitationCount = grounding.unknown }
            data.tasks[index].status = .completed
            data.tasks[index].response = response
            data.tasks[index].activity = "完了"
            if voiceSettings.enabled { voice.speak(response, settings: voiceSettings) }
            summary = MemoryContext.localSummary(data.tasks)
            setPet(.completed)
            Task {
                try? await Task.sleep(for: .seconds(8))
                if activeTaskID == nil && petState == .completed {
                    setPet(.idle)
                    pushState()
                }
            }
        } else {
            data.tasks[index].reflection = nil
            data.tasks[index].status = .failed
            data.tasks[index].activity = error?.localizedDescription ?? "実行に失敗しました。"
            setPet(.attention)
        }
        _ = persist { _ in }
        runNext()
    }

    private func cancel(_ id: UUID) {
        guard let index = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        if id == activeTaskID {
            guard cancelledTaskID != id else { return }
            cancelledTaskID = id
            data.tasks[index].activity = "停止しています…"
            pushState()
            router.cancel()
        } else if data.tasks[index].status == .queued && persist({ candidate in
            candidate.tasks[index].status = .cancelled
            candidate.tasks[index].activity = "送信を取り消しました。"
        }) {
            pendingPrompts.removeValue(forKey: id)
        }
    }

    private func setPet(_ state: PetState) {
        petState = state
        companionView?.state = displayPetState
    }

    private var displayPetState: PetState {
        if evolutionGate.state.stopped { return .paused }
        if [.requesting, .recording, .finishing].contains(voice.state.inputStatus) { return .listening }
        if activeTaskID != nil { return petState }
        if evolutionActivity != nil { return .experimenting }
        if actions.jobs.contains(where: { $0.status == .running || $0.status == .verifying }) { return .executing }
        if actions.jobs.contains(where: { $0.status == .planning }) { return .planning }
        if actions.jobs.contains(where: { $0.status == .awaitingApproval }) || pendingApproval != nil { return .awaitingApproval }
        if lab.isBusy, let stage = lab.stage {
            switch stage {
            case .planning: return .exploring
            case .research, .designing: return .researching
            case .computing: return .computing
            case .experiment, .verifying: return .experimenting
            case .awaitingApproval: return .awaitingApproval
            case .creating: return .creating
            default: break
            }
        }
        if lab.state.pending != nil || evolutionGate.state.tickets.contains(where: { $0.status == .waiting && $0.expiresAt > Date() }) {
            return .awaitingApproval
        }
        if Date().timeIntervalSince(researchDiscoveryAt) < 12 { return .discovery }
        if let latest = actions.jobs.max(by: { $0.updatedAt < $1.updatedAt }),
           Date().timeIntervalSince(latest.updatedAt) < 8 {
            if latest.status == .completed { return .completed }
            if latest.status == .failed { return .attention }
        }
        if lab.state.settings.mode == .paused || lab.stage == .paused { return .paused }
        if lab.stage == .failed { return .attention }
        return petState
    }

    @objc private func researchWillSleep() { lab.sleepChanged(true) }
    @objc private func researchDidWake() { lab.sleepChanged(false) }

    @objc private func showResearch() {
        researchFocus += 1
        statusItem?.button?.title = CoreConfig.current.assistantName
        statusItem?.button?.toolTip = CoreConfig.current.assistantName
        showChat()
    }

    private func researchDiscovered(_ title: String, policy: String) {
        guard policy != "off" else { return }
        statusItem?.button?.title = "\(CoreConfig.current.assistantName) •"
        statusItem?.button?.toolTip = "Research finished: \(title)"
        if policy == "pet" {
            researchDiscoveryAt = Date()
            updateActivity()
        }
    }

    private func exportResearch(_ id: UUID) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "このフォルダに書き出す"
        panel.beginSheetModal(for: chatWindow) { [weak self] response in
            guard let self, response == .OK, let directory = panel.url else { return }
            do {
                let result = try self.lab.export(id: id, directory: directory)
                NSWorkspace.shared.activateFileViewerSelecting([result])
            } catch {
                self.notice = error.localizedDescription
                self.pushState()
            }
        }
    }

    private func handleResearchAction(_ action: String, body: [String: Any]) {
        let id = (body["id"] as? String).flatMap(UUID.init(uuidString:))
        switch action {
        case "researchOpened":
            statusItem?.button?.title = CoreConfig.current.assistantName
            statusItem?.button?.toolTip = CoreConfig.current.assistantName
        case "researchSettings":
            if let settings = body["settings"], JSONSerialization.isValidJSONObject(settings),
               let bytes = try? JSONSerialization.data(withJSONObject: settings), bytes.count < 4_000,
               let parsed = try? JSONDecoder().decode(ResearchSettings.self, from: bytes) { lab.configure(parsed) }
        case "researchPhilosophy":
            if let text = body["text"] as? String { lab.setPhilosophy(text) }
        case "researchExplore": lab.explore()
        case "researchStart":
            if body["id"] == nil || id != nil { lab.start(id: id, topic: body["topic"] as? String) }
        case "researchPause": lab.pause()
        case "researchInterrupt": lab.interruptCurrent()
        case "researchEnd": if let id { lab.end(id) }
        case "researchResume": lab.resume(id)
        case "researchBranch": if let id { lab.startScientificContinuation(id, kind: .branch) }
        case "researchReverify": if let id { lab.startScientificContinuation(id, kind: .reverify) }
        case "researchSkipLiterature": if let id { lab.skipScientificLiterature(id) }
        case "researchArchive": if let id { lab.pause(id: id) }
        case "researchFeedback":
            if let id, let text = body["text"] as? String {
                lab.feedback(projectID: id, text: text, ratings: body["ratings"] as? [String: Int] ?? [:])
            }
        case "researchLiterature":
            guard let id else { return }
            let rawMode = body["mode"] as? String ?? "search"
            guard let operation = LiteratureOperation(rawValue: rawMode) else { return }
            let raw = body["providers"] as? [String] ?? (body["provider"] as? String).map { [$0] } ?? []
            let providers = raw.compactMap(ResearchProvider.init(rawValue:))
            guard raw.count == providers.count, raw.count <= 5 else { return }
            lab.requestLiterature(projectID: id, query: body["query"] as? String ?? "", providers: providers,
                                  operation: operation, assetID: (body["assetId"] as? String).flatMap(UUID.init(uuidString:)))
        case "researchOpenJstage":
            if let url = URL(string: "https://www.jstage.jst.go.jp/static/pages/WebAPI/-char/ja") { NSWorkspace.shared.open(url) }
        case "researchOpenSource":
            if let id, let assetID = (body["assetId"] as? String).flatMap(UUID.init(uuidString:)),
               let url = lab.jstageCitationURL(projectID: id, assetID: assetID) { NSWorkspace.shared.open(url) }
        case "researchApprove": if let id { lab.approve(id) }
        case "researchReject": if let id { lab.reject(id) }
        case "researchApproveModel", "researchRejectModel":
            if let id { lab.delegation.resolve(id, confirmed: action == "researchApproveModel") }
        case "researchExport": if let id { exportResearch(id) }
        case "researchSource":
            if let id, let assetID = (body["assetId"] as? String).flatMap(UUID.init(uuidString:)) {
                do {
                    let source = try lab.studioSource(id: id, assetID: assetID)
                    showStudioSource(source)
                } catch {
                    notice = error.localizedDescription
                    pushState()
                }
            }
        case "researchPreview":
            if let id, let assetID = (body["assetId"] as? String).flatMap(UUID.init(uuidString:)) {
                previewTask?.cancel()
                previewTask = Task { @MainActor [weak self] in
                    guard let self, !Task.isCancelled, !self.evolutionGate.state.stopped else { return }
                    do {
                        let preview = try self.lab.preview(id: id, assetID: assetID)
                        try await self.labPreview.show(title: preview.title, html: preview.html)
                    } catch {
                        guard !Task.isCancelled else { return }
                        self.notice = error.localizedDescription
                        self.pushState()
                    }
                }
            }
        default: break
        }
    }

    private func handleCollectiveAction(_ action: String, body: [String: Any]) {
        let textID = body["id"] as? String
        let id = textID.flatMap(UUID.init(uuidString:))
        do {
            switch action {
            case "collectiveStart":
                switch CollectiveKind(rawValue: body["kind"] as? String ?? "") {
                case .research:
                    let supplied = body["researchID"] as? String
                    let parent = supplied.flatMap(UUID.init(uuidString:))
                    guard supplied == nil || parent != nil else { throw CollectiveFailure.invalid }
                    lab.startCollective(topic: body["goal"] as? String, parentID: parent)
                case .organization:
                    try lab.startOrganization(goal: body["goal"] as? String ?? "", source: body["source"] as? String ?? "")
                case nil: throw CollectiveFailure.invalid
                }
            case "collectivePause":
                if let id { try lab.pauseCollective(id) }
            case "collectiveResume", "collectiveRetry":
                if let id { try lab.resumeCollective(id) }
            case "collectiveStop", "collectiveUnstop":
                if action == "collectiveStop", lab.collectiveWorkerID != nil { lab.interruptCurrent() }
                try collective.stop(action == "collectiveStop")
            case "collectiveAuto":
                guard let enabled = body["enabled"] as? Bool else { throw CollectiveFailure.invalid }
                var settings = lab.currentSettings
                settings.collectiveEnabled = enabled
                lab.configure(settings)
            case "collectiveSaveAgent":
                guard let name = body["name"] as? String, let role = (body["role"] as? String).flatMap(CollectiveRole.init),
                      let permissions = body["permissions"] as? [String] else { throw CollectiveFailure.invalid }
                let rights = permissions.compactMap(CollectiveCapability.init)
                guard Set(permissions).count == rights.count else { throw CollectiveFailure.invalid }
                let existing = textID.flatMap(collective.agent)
                guard textID == nil || existing != nil else { throw CollectiveFailure.invalid }
                let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let agent = CollectiveAgent(id: textID ?? Self.evolutionAgentID(normalizedName, role: role).uuidString, name: normalizedName,
                    role: role, specialty: body["specialty"] as? String, instructions: body["instructions"] as? String ?? "",
                    privateNote: body["privateNote"] as? String,
                    engine: body["engine"] as? String ?? "local", model: body["model"] as? String ?? "",
                    permissions: rights, status: existing?.status ?? .enabled)
                try EvolutionInputGuard.check(ResearchLab.studioJSON(agent))
                let expands = existing.map { $0.role != agent.role || !Set(agent.permissions).isSubset(of: Set($0.permissions)) } ?? true
                if expands {
                    try proposeAgentChange(agent, existing: existing)
                } else {
                    try collective.configure(agent, isNew: false)
                }
            case "collectiveAgentStatus":
                guard let textID, let status = (body["status"] as? String).flatMap(CollectiveAgentStatus.init) else {
                    throw CollectiveFailure.invalid
                }
                if status != .enabled, let work = lab.collectiveWorkerID,
                   collective.state.tasks.contains(where: { $0.projectID == work && $0.agentID == textID && $0.status == .running }) {
                    lab.interruptCurrent()
                }
                try collective.setAgentStatus(textID, status)
            default: break
            }
        } catch { collective.note(error) }
    }

    private func showStudioSource(_ source: (title: String, text: String)) {
        let frame = NSRect(x: 0, y: 0, width: 680, height: 480)
        let window = studioSourceWindow ?? NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable],
                                                    backing: .buffered, defer: false)
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.string = source.text
            view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            view.textContainerInset = NSSize(width: 14, height: 10)
            view.isEditable = false
            view.isRichText = false
        }
        window.title = source.title
        window.contentView = scroll
        window.isReleasedWhenClosed = false
        if studioSourceWindow == nil { window.center() }
        studioSourceWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    private func updateActivity() {
        companionView?.state = displayPetState
        pushState()
    }

    @objc private func startVoiceFromPet() {
        guard !evolutionGate.state.stopped else { return }
        voiceFocusRevision += 1
        showChat()
        voice.startInput()
    }

    @objc private func stopVoicePlayback() { voice.stopSpeaking() }

    private func runMemoryAction(_ call: ActionCall, id: UUID) throws -> ActionResult {
        guard storageAvailable else { throw ActionError.unavailable }
        let args = call.args
        if call.tool == .recall {
            let matches = MemorySearch.rank(data.memories, query: args["query", default: ""]).candidates.filter(\.eligible).prefix(5)
            let lines = matches.map {
                "[\($0.note.id.uuidString)] \($0.note.category.rawValue) · \($0.note.source)\n\($0.note.groundingExcerpt ?? $0.note.text)"
            }
            return .init(summary: "\(matches.count)件の関連記憶", text: lines.joined(separator: "\n\n"))
        }
        guard call.tool == .draft, let category = args["category"].flatMap(MemoryCategory.init(rawValue:)),
              category != .identity else { throw ActionError.unavailable }
        let body = args["text", default: ""]
        let title = args["title", default: ""]
        let all = data.memories + data.memoryDrafts
        let normalized = body.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        if let duplicate = all.first(where: {
            $0.text.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines) == normalized
        }) {
            return .init(summary: "同じ内容の記憶または候補があります。", text: duplicate.id.uuidString)
        }
        let possible = MemorySearch.rank(all, query: title).candidates.filter(\.eligible).prefix(3).map {
            "類似候補 · \($0.note.transfer?.title ?? String($0.note.text.prefix(50))) · \($0.note.id.uuidString)"
        }
        let meta = TransferMetadata(title: title, kind: .note, documentDate: String(Date().formatted(.iso8601).prefix(10)),
                                    importance: 0.5, tags: [], evidence: .analysis, externalAllowed: false)
        let note = MemoryNote(id: id, text: body, category: category, source: args["source", default: ""],
                              confidence: 0.5, transfer: meta)
        guard note.isValid, data.memoryDrafts.count < 100, persist({ $0.memoryDrafts.append(note) }) else { throw ActionError.storage }
        return .init(summary: "未確認の候補を保存しました。「記憶」で確認できます。",
                     text: ([note.id.uuidString] + possible).joined(separator: "\n"))
    }

    @discardableResult
    private func persist(identityReceipt: EvolutionGateReceipt? = nil, _ edit: (inout LocalData) -> Void) -> Bool {
        guard storageAvailable else {
            notice = "ローカルデータを開けないため保存できません。"
            pushState()
            return false
        }
        var candidate = data
        edit(&candidate)
        do {
            try EvolutionIdentityChange.checkWrite(from: data, to: candidate, receipt: identityReceipt)
            try storage.write(candidate, to: storage.dataURL)
            data = candidate
            notice = ""
            pushState()
            return true
        } catch {
            notice = "ローカルデータを保存できませんでした。\(error.localizedDescription)"
            pushState()
            return false
        }
    }

    private func exportData() {
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [.json]
        dialog.nameFieldStringValue = "YURA-backup.json"
        dialog.beginSheetModal(for: chatWindow) { [weak self] result in
            guard result == .OK, let self, let url = dialog.url else { return }
            do {
                try self.storage.write(self.data, to: url)
                self.exportLocation = url.path
                self.notice = "バックアップを保存しました。"
            } catch {
                self.notice = "バックアップを保存できませんでした。"
            }
            self.pushState()
        }
    }

    private func importData() {
        let dialog = NSOpenPanel()
        dialog.allowedContentTypes = [.json, .plainText, UTType(filenameExtension: "md") ?? .plainText]
        dialog.allowsMultipleSelection = false
        dialog.beginSheetModal(for: chatWindow) { [weak self] result in
            guard result == .OK, let self, let url = dialog.url else { return }
            self.loadImport(url)
        }
    }

    private func stageMemoryReview(_ url: URL) {
        guard !evolutionGate.state.stopped else { return }
        do {
            let review = try storage.readMemoryReview(from: url)
            var staged = data
            try review.apply(to: &staged)
            try EvolutionInputGuard.checkImport(staged.memoryDrafts)
            if persist({ $0 = staged }) {
                notice = "記憶の候補を確認待ちに追加しました。"
                pushState()
            }
        } catch {
            notice = "記憶の候補を読み込めません。\(error.localizedDescription)"
            pushState()
        }
    }

    private func loadImport(_ url: URL, transferOnly: Bool = false) {
        guard !evolutionGate.state.stopped else { return }
        do {
            let imported = try storage.readImport(from: url)
            switch imported {
            case .identityTransfer(let package): try EvolutionInputGuard.checkImport(package)
            case .backup(let backup): try EvolutionInputGuard.checkImport(backup)
            case .notes(let notes): try EvolutionInputGuard.checkImport(notes)
            }
            if case .identityTransfer(let package) = imported {
                guard transferDraft == nil, pendingApproval == nil, contextPreview == nil else { return }
                let id = UUID()
                transferDraft = (id, package)
                transferPreview = TransferPreview(
                    id: id, title: package.title, documentDate: package.documentDate, core: package.core,
                    identityConflict: data.personality != LocalData.defaultPersonality && data.personality != package.core,
                    entries: package.entries.map { entry in
                        let (status, existing) = package.collision(for: entry, text: entry.text, in: data.memories)
                        return .init(entry: entry, status: status, existingText: existing?.text)
                    }
                )
                notice = ""
                showChat()
            } else if !transferOnly {
                reviewImport(imported)
            } else {
                throw IdentityTransfer.TransferError.invalidPackage
            }
        } catch {
            notice = "データを読み込めませんでした。\(error.localizedDescription)"
            pushState()
        }
    }

    private func resolveTransfer(_ body: [String: Any], approve: Bool) {
        guard let draft = transferDraft, let raw = body["id"] as? String, UUID(uuidString: raw) == draft.id else { return }
        if !approve {
            transferDraft = nil
            transferPreview = nil
            notice = "取り込みをキャンセルしました。"
            pushState()
            return
        }
        do {
            guard let edits = body["entries"] as? [[String: Any]], edits.count <= draft.package.entries.count else {
                throw IdentityTransfer.TransferError.invalidSelection
            }
            var selection: [UUID: String] = [:]
            for edit in edits {
                guard let rawID = edit["id"] as? String, let id = UUID(uuidString: rawID),
                      let text = edit["text"] as? String, selection[id] == nil else {
                    throw IdentityTransfer.TransferError.invalidSelection
                }
                selection[id] = text
            }
            let applyCore = body["applyCore"] as? Bool == true
            let core = body["core"] as? String
            guard !applyCore || core != nil else { throw IdentityTransfer.TransferError.invalidSelection }

            var candidate = data
            for text in selection.values { try EvolutionInputGuard.check(text) }
            let count = try draft.package.apply(to: &candidate, core: applyCore ? core : nil, selection: selection)
            if try saveImport(candidate, success: "選択した項目を \(count) 件追加しました。") {
                transferDraft = nil
                transferPreview = nil
                pushState()
            }
        } catch {
            notice = error.localizedDescription
            pushState()
        }
    }

    private func saveImport(_ imported: LocalData, success: String) throws -> Bool {
        guard !evolutionGate.state.stopped else { throw EvolutionGateError.stopped }
        var candidate = imported
        let change = try EvolutionIdentityChange.prepareImport(&candidate, current: data)
        guard persist({ $0 = candidate }) else { return false }
        notice = success
        if let change {
            do {
                try requestIdentity(change)
                notice += " 人格の変更は「進化 → 承認」で本人確認を待っています。"
            } catch {
                notice += " 人格設定は維持しました。" + error.localizedDescription
            }
        }
        return true
    }

    private func reviewImport(_ imported: ImportedData) {
        let confirmation = NSAlert()
        confirmation.messageText = "YURAに取り込みますか？"
        switch imported {
        case .identityTransfer: return
        case .notes(let notes):
            confirmation.informativeText = "選択したファイルの記憶 \(notes.count) 件を追加します。"
        case .backup(let backup):
            confirmation.informativeText = "会話 \(backup.tasks.count) 件と記憶 \(backup.memories.count) 件を統合します。人格の変更は「進化」で別途本人確認します。現在のエンジン設定を維持し、新しい移植記憶の外部送信許可は引き継ぎません。"
        }
        confirmation.addButton(withTitle: "取り込む")
        confirmation.addButton(withTitle: "キャンセル")
        confirmation.beginSheetModal(for: chatWindow) { [weak self] result in
            guard result == .alertFirstButtonReturn, let self, !self.evolutionGate.state.stopped else { return }
            var current = self.data
            switch imported {
            case .identityTransfer: break
            case .notes(let notes):
                current.mergeNotes(notes)
            case .backup(var backup):
                backup.interruptPendingTasks()
                current.personality = backup.personality
                current.transferredCoreActive = backup.transferredCoreActive
                var archives = Set(current.identityArchives.map(\.digest))
                current.identityArchives.append(contentsOf: backup.identityArchives.filter { archives.insert($0.digest).inserted })
                current.mergeNotes(backup.memories)
                let known = Set(current.memories.map(\.id) + current.memoryDrafts.map(\.id))
                let remaining = max(0, 100 - current.memoryDrafts.count)
                current.memoryDrafts.append(contentsOf: backup.memoryDrafts.filter { !known.contains($0.id) }.prefix(remaining))
                let taskIDs = Set(current.tasks.map(\.id))
                for var task in backup.tasks where !taskIDs.contains(task.id) {
                    task.verifiedFacts = nil
                    current.tasks.append(task)
                }
                current.tasks.sort { $0.createdAt < $1.createdAt }
            }
            do {
                if try self.saveImport(current, success: "データを取り込みました。") {
                    self.summary = MemoryContext.localSummary(self.data.tasks)
                }
            } catch { self.notice = error.localizedDescription }
            self.pushState()
        }
    }

    private func saveMemory(_ body: [String: Any]) {
        guard let text = (body["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let raw = body["category"] as? String, let category = MemoryCategory(rawValue: raw) else { return }
        let source = (body["source"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        do { try EvolutionInputGuard.check(text); try EvolutionInputGuard.check(source ?? "") }
        catch { notice = error.localizedDescription; pushState(); return }
        let existingID = (body["id"] as? String).flatMap(UUID.init(uuidString:))
        let index = existingID.flatMap { id in data.memories.firstIndex(where: { $0.id == id }) }
        if existingID != nil && index == nil {
            notice = "編集対象の記憶が見つかりません。"
            pushState()
            return
        }
        let draftID = (body["draftId"] as? String).flatMap(UUID.init(uuidString:))
        let draft = draftID.flatMap { id in data.memoryDrafts.first { $0.id == id } }
        if draftID != nil && (draft == nil || existingID != nil) {
            notice = "確認する記憶の候補が見つかりません。"
            pushState()
            return
        }
        let now = localTimestamp()
        let original = index.map { data.memories[$0] } ?? draft
        var metadata = original?.transfer
        let changed = original.map { text != $0.text } ?? false
        if changed {
            metadata?.editedFromSource = true
        }
        if draft != nil {
            metadata?.externalAllowed = false
        } else if let externalAllowed = body["externalAllowed"] as? Bool, metadata != nil {
            metadata?.externalAllowed = externalAllowed
        }
        let confidence = body.keys.contains("confidence") ? body["confidence"] as? Double : original?.confidence
        let note = MemoryNote(id: existingID ?? draftID ?? UUID(), text: text, category: category,
                              source: source.flatMap { $0.isEmpty ? nil : $0 } ?? original?.source ?? "手動登録",
                              createdAt: index.map { data.memories[$0].createdAt } ?? now,
                              updatedAt: now, confidence: confidence, transfer: metadata,
                              relationships: changed ? nil : original?.relationships,
                              groundingExcerpt: changed ? nil : original?.groundingExcerpt)
        guard note.isValid else {
            notice = "記憶の内容、出典、確度を確認してください。"
            pushState()
            return
        }
        if persist({ candidate in
            if let index {
                candidate.memories[index] = note
            } else {
                candidate.memories.append(note)
                if let draftID { candidate.memoryDrafts.removeAll { $0.id == draftID } }
            }
        }) {
            notice = "記憶を保存しました。"
            pushState()
        }
    }

    private func startupState() -> (String, String) {
        switch SMAppService.mainApp.status {
        case .enabled: ("enabled", "macOSログイン時に起動します。")
        case .notRegistered, .notFound: ("disabled", "ログイン時の起動はオフです。")
        case .requiresApproval: ("requiresApproval", "システム設定の「ログイン項目」でYURAを許可してください。")
        @unknown default: ("unavailable", "ログイン項目の状態を取得できません。")
        }
    }

    private func setStartup(_ enabled: Bool) {
        do {
            let service = SMAppService.mainApp
            if enabled && service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            } else if enabled && service.status != .enabled {
                try service.register()
            } else if !enabled && (service.status == .enabled || service.status == .requiresApproval) {
                try service.unregister()
            }
            notice = ""
        } catch {
            notice = "ログイン項目を更新できませんでした。\(error.localizedDescription)"
        }
        pushState()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "yura", message.frameInfo.isMainFrame,
              message.webView === webView,
              message.frameInfo.request.url?.isFileURL == true,
              message.frameInfo.request.url?.standardizedFileURL.path == webRoot.appendingPathComponent("index.html").standardizedFileURL.path,
              let body = message.body as? [String: Any], let action = body["action"] as? String else { return }
        if evolutionGate.state.stopped && Self.blockedWhileStopped(action) {
            evolutionNotice = EvolutionGateError.stopped.localizedDescription
            pushState()
            return
        }
        switch action {
        case "ready":
            webReady = true
            pushState()
        case "setLanguage":
            if let lang = body["lang"] as? String {
                CoreL10n.setLanguage(lang)
                pushState()
            }
        case let name where name.hasPrefix("collective"):
            handleCollectiveAction(name, body: body)
        case let name where name.hasPrefix("evolution"):
            handleEvolution(name, body: body)
        case "send":
            if let id = body["submissionId"] as? String, !id.isEmpty, id.utf8.count <= 100 {
                prepareSend(body, submissionID: id)
            }
        case "confirmSend", "rejectSend":
            if let id = (body["id"] as? String).flatMap(UUID.init(uuidString:)) {
                resolveApproval(id, confirmed: action == "confirmSend")
            }
        case "updateApprovalMemories":
            updateApprovalMemories(body)
        case "cancel":
            if let id = (body["id"] as? String).flatMap(UUID.init(uuidString:)) { cancel(id) }
        case "retryConnection":
            refreshConnections((body["engine"] as? String).flatMap(EngineID.init(rawValue:)))
        case "saveEnginePreferences":
            saveEnginePreferences(body)
        case "setStartup":
            if let enabled = body["enabled"] as? Bool { setStartup(enabled) }
        case "savePersonality":
            if let text = body["text"] as? String, text.utf8.count <= 10_000, text != data.personality {
                do {
                    var candidate = data
                    candidate.personality = text
                    if let change = try EvolutionIdentityChange.operation(from: data, to: candidate) { try requestIdentity(change) }
                } catch { evolutionNotice = error.localizedDescription }
                pushState()
            }
        case "saveMemory": saveMemory(body)
        case "deleteMemory":
            if let id = (body["id"] as? String).flatMap(UUID.init(uuidString:)),
               let memory = data.memories.first(where: { $0.id == id }) {
                proposeEvolutionChange(kind: .deleteMemory, target: id.uuidString,
                                       current: (try? ResearchLab.studioJSON(memory)) ?? "", replacement: "",
                                       purpose: "選んだ記憶を削除", permissions: ["指定した記憶の削除"])
            }
        case "importData": importData()
        case "approveTransfer", "rejectTransfer":
            resolveTransfer(body, approve: action == "approveTransfer")
        case "inspectContext":
            if transferDraft == nil, pendingApproval == nil,
               let raw = body["id"] as? String, let id = UUID(uuidString: raw) {
                contextPreview = inspectedContexts.first { $0.id == id }
                pushState()
            }
        case "hideContext":
            contextPreview = nil
            pushState()
        case "startAction":
            if let goal = body["goal"] as? String {
                do { try EvolutionInputGuard.check(goal) }
                catch { notice = error.localizedDescription; pushState(); return }
                actions.submit(goal); lab.yieldToUser(); runNext()
            }
        case "startTool":
            if let raw = body["tool"] as? String, let tool = ActionTool(rawValue: raw), let args = body["args"] as? [String: String] {
                do { for value in args.values { try EvolutionInputGuard.check(value) } }
                catch { notice = error.localizedDescription; pushState(); return }
                actions.submit(.init(tool: tool, args: args))
                runNext()
            }
        case "approveAction", "cancelAction", "retryAction", "synthesizeAction", "openActionArtifact":
            guard let id = (body["id"] as? String).flatMap(UUID.init(uuidString:)) else { return }
            switch action {
            case "approveAction":
                if let stepID = (body["stepId"] as? String).flatMap(UUID.init(uuidString:)) { actions.approve(id, stepID: stepID) }
            case "cancelAction": actions.cancel(id)
            case "retryAction": actions.retry(id)
            case "synthesizeAction": actions.synthesize(id)
            case "openActionArtifact":
                if let stepID = (body["stepId"] as? String).flatMap(UUID.init(uuidString:)), let url = actions.artifact(id, stepID: stepID) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            default: break
            }
            if action == "approveAction" || action == "synthesizeAction" || action == "retryAction" { lab.yieldToUser() }
            runNext()
        case "openActionWorkspace":
            if actions.available, (try? actions.workspace.prepare()) != nil { NSWorkspace.shared.open(actions.workspace.root) }
        case "startVoice": voice.startInput()
        case "stopVoice": voice.stopInput()
        case "cancelVoice": voice.cancelInput()
        case "stopSpeaking": voice.stopSpeaking()
        case "speakTask":
            if let id = (body["id"] as? String).flatMap(UUID.init(uuidString:)),
               let task = data.tasks.first(where: { $0.id == id && $0.status == .completed }) {
                voice.speak(task.response, settings: voiceSettings)
            }
        case "saveVoice":
            if let enabled = body["enabled"] as? Bool, let rate = body["rate"] as? Double, rate.isFinite {
                let id = body["voiceID"] as? String
                let installed = voice.state.voices.first(where: { $0.id == id })?.id
                voiceSettings = .init(enabled: enabled, voiceID: installed, rate: min(1.5, max(0.5, rate)))
                if let encoded = try? JSONEncoder().encode(voiceSettings) {
                    defaults.set(encoded, forKey: "voiceSettings")
                    if !enabled { voice.stopSpeaking() }
                    pushState()
                }
            }
        case let researchAction where researchAction.hasPrefix("research"):
            handleResearchAction(researchAction, body: body)
        case "exportData": exportData()
        case "openDataFolder": NSWorkspace.shared.open(storage.folder)
        case "hide": hideChat()
        default: break
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, url.isFileURL,
              url.standardizedFileURL.path == webRoot.appendingPathComponent("index.html").standardizedFileURL.path,
              action.targetFrame?.isMainFrame == true else {
            return .cancel
        }
        return .allow
    }

    private func pushState() {
        companionView?.state = displayPetState
        guard webReady else { return }
        lastUpdate = Date()
        let startup = startupState()
        let kinds: [RequestKind] = [.chat, .task, .memory]
        var routes: [String: EngineTarget] = [:]
        for kind in kinds {
            routes[kind.rawValue] = try? router.target(for: kind, preferences: data.preferences)
        }
        let active = activeTaskID.flatMap { id in data.tasks.first { $0.id == id } }
        let activeTarget = active.map { EngineTarget(engine: $0.engine, model: $0.model) }
        let state = WebState(engines: router.inventory, preferences: data.preferences, routes: routes,
                             startup: startup.0, startupMessage: startup.1, personality: data.personality,
                             transferredCoreActive: data.transferredCoreActive,
                             memories: data.memories, memoryDrafts: data.memoryDrafts, tasks: data.tasks, activeTaskId: activeTaskID,
                             notice: notice, petState: displayPetState, exportLocation: exportLocation,
                             summary: summary, selfModel: runtimeState(for: activeTarget ?? routes[RequestKind.chat.rawValue]),
                             pendingApproval: pendingApproval?.approval,
                             submissionReceipt: submissionReceipt, transferPreview: transferPreview,
                             contextPreview: contextPreview.flatMap { selected in inspectedContexts.first { $0.id == selected.id } },
                             inspectableContextIds: inspectedContexts.map(\.id),
                             actionJobs: actions.jobs, actionTools: ActionTool.allCases.map(\.spec),
                             actionRoot: actions.workspace.root.path, actionNotice: actions.notice,
                             voice: voice.state, voiceSettings: voiceSettings, voiceFocusRevision: voiceFocusRevision,
                             research: lab.state, researchFocus: researchFocus, collective: collective.presentation,
                             evolution: evolutionPresentation())
        guard let encoded = try? JSONEncoder().encode(state),
              let object = try? JSONSerialization.jsonObject(with: encoded) else { return }
        webView.callAsyncJavaScript("window.yuraUpdate(state)", arguments: ["state": object],
                                    in: nil, in: .page, completionHandler: nil)
    }

    private struct SubmissionReceipt: Encodable {
        var id: String
        var accepted: Bool
    }

    private struct PreparedSubmission {
        var id = UUID()
        var expiresAt = Date().addingTimeInterval(300)
        var submissionID: String
        var task: YuraTask
        var execution: ExecutionContext
        var memoryChoices: [MemoryNote]
        var automaticMemory: Bool
        var rebuild: ((Set<UUID>) -> MemoryContext.Plan)?
        var selectedMemoryIDs: Set<UUID> = []

        var approval: Approval {
            let choices = memoryChoices.map {
                MemoryChoice(id: $0.id, title: $0.transfer?.title ?? String($0.text.prefix(42)),
                             category: $0.category, source: $0.source, text: $0.groundingExcerpt ?? $0.text)
            }
            return Approval(id: id, submissionId: submissionID, engine: task.engine, model: task.model,
                            payload: execution.payload, memoryTrace: execution.trace, memoryChoices: choices,
                            selectedMemoryIds: choices.map(\.id).filter { selectedMemoryIDs.contains($0) })
        }
    }

    private struct ExecutionContext {
        var payload: String
        var trace: MemorySearchTrace
        var reflection: ResponseReflection.Context
    }

    private struct MemoryChoice: Encodable {
        var id: UUID
        var title: String
        var category: MemoryCategory
        var source: String
        var text: String
    }

    private struct Approval: Encodable {
        var id: UUID
        var submissionId: String
        var engine: EngineID
        var model: String
        var payload: String
        var memoryTrace: MemorySearchTrace
        var memoryChoices: [MemoryChoice]
        var selectedMemoryIds: [UUID]
    }

    private struct TransferPreview: Encodable {
        struct Row: Encodable {
            var entry: IdentityTransfer.Entry
            var status: IdentityTransfer.Collision
            var existingText: String?

            func encode(to encoder: Encoder) throws {
                try entry.encode(to: encoder)
                enum Key: String, CodingKey { case status, existingText }
                var output = encoder.container(keyedBy: Key.self)
                try output.encode(status, forKey: .status)
                try output.encodeIfPresent(existingText, forKey: .existingText)
            }
        }

        var id: UUID
        var title: String
        var documentDate: String
        var core: String
        var identityConflict: Bool
        var entries: [Row]
    }

    private struct ContextPreview: Encodable {
        var id: UUID
        var engine: EngineID
        var model: String
        var payload: String
        var memoryTrace: MemorySearchTrace
    }

    private struct WebState: Encodable {
        var engines: [EngineStatus]
        var preferences: EnginePreferences
        var routes: [String: EngineTarget]
        var startup: String
        var startupMessage: String
        var personality: String
        var transferredCoreActive: Bool
        var memories: [MemoryNote]
        var memoryDrafts: [MemoryNote]
        var tasks: [YuraTask]
        var activeTaskId: UUID?
        var notice: String
        var petState: PetState
        var exportLocation: String?
        var summary: String?
        var selfModel: SelfModel
        var pendingApproval: Approval?
        var submissionReceipt: SubmissionReceipt?
        var transferPreview: TransferPreview?
        var contextPreview: ContextPreview?
        var inspectableContextIds: [UUID]
        var actionJobs: [ActionJob]
        var actionTools: [ActionSpec]
        var actionRoot: String
        var actionNotice: String
        var voice: VoiceState
        var voiceSettings: VoiceSettings
        var voiceFocusRevision: Int
        var research: ResearchLabState
        var researchFocus: Int
        var collective: CollectiveSnapshot
        var evolution: EvolutionWebState
    }
}

private struct EvolutionArchiveChoice: Encodable {
    let researchID: UUID
    let assetID: UUID
    let title: String
}

private struct EvolutionWebState: Encodable {
    let localUsage: OllamaService.Usage?
    let learning: EvolutionLearningState
    let capability: EvolutionCapabilityState
    let gate: EvolutionGate.Journal
    let rows: [EvolutionTaskRow]
    let notice: String
    let activity: String?
    let feedbackChoices: [EvolutionArchiveChoice]
    let workChoices: [EvolutionArchiveChoice]
}

private extension YuraApplication {
    struct EvolutionEdit: Codable {
        let previousDigest: String
        let replacement: String
    }

    struct AgentEdit: Codable {
        let prior: String?
        let proposed: CollectiveAgent
    }

    static func evolutionDigest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func evolutionAgentID(_ name: String, role: CollectiveRole) -> UUID {
        let identity = name.precomposedStringWithCanonicalMapping.lowercased() + "/" + role.rawValue
        let bytes = Array(SHA256.hash(data: Data(identity.utf8)))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5],
                           (bytes[6] & 0x0f) | 0x50, bytes[7], (bytes[8] & 0x3f) | 0x80,
                           bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    static func blockedWhileStopped(_ action: String) -> Bool {
        if action.hasPrefix("evolution") {
            return !["evolutionStop", "evolutionView", "evolutionRefresh", "evolutionReject",
                     "evolutionDisableSkill", "evolutionDisableCapability", "evolutionSchedule"].contains(action)
        }
        if ["send", "confirmSend", "startAction", "startTool", "approveAction", "retryAction", "synthesizeAction",
            "startVoice", "speakTask", "collectiveUnstop", "retryConnection",
            "savePersonality", "deleteMemory", "approveTransfer", "importData", "researchPreview", "researchExplore", "researchStart",
            "researchResume", "researchBranch", "researchReverify", "researchSkipLiterature", "researchApprove",
            "researchApproveModel", "researchLiterature", "researchOpenSource", "researchOpenJstage", "collectiveStart",
            "collectiveResume", "collectiveRetry", "collectiveSaveAgent", "evolutionApprove"].contains(action) { return true }
        return false
    }

    func loadEvolution() {
        do {
            try evolutionGate.load()
            try evolutionLearning.load()
            try evolutionCapabilities.load()
            try evolutionLedger.load()
            try reconcileEvolutionApprovals()
        } catch {
            evolutionNotice = error.localizedDescription
        }
        evolutionGate.onChange = { [weak self] in self?.updateActivity() }
        evolutionTimer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                try? self?.reconcileEvolutionApprovals()
                self?.reviewEvolutionWhenDue()
            }
        }
    }

    func reconcileEvolutionApprovals() throws {
        try evolutionGate.expireWaiting()
        for row in evolutionLedger.state.rows where row.status == .awaitingApproval {
            guard let id = row.approvalID, let stored = evolutionGate.ticket(id), stored.status != .waiting else { continue }
            let cancelled = stored.status == .rejected
            try evolutionLedger.transition(row.id, status: cancelled ? .cancelled : .onHold,
                                           issue: cancelled ? "本人による却下" : "承認が失効しました。再度、内容を確認してください。")
        }
    }

    func evolutionRows(verify: Bool) -> [EvolutionTaskRow] {
        evolutionLedger.projection(tasks: data.tasks, actionJobs: actions.jobs, research: lab.state,
            collective: collective.state, archive: lab.archive, workspace: actions.workspace,
            verifyArtifacts: verify, conversationApproval: pendingApproval?.approval.id)
    }

    func evolutionReviewRows() -> [EvolutionTaskRow] {
        evolutionLedger.reviewInputs(evolutionRows(verify: true))
    }

    func evolutionPresentation() -> EvolutionWebState {
        let studies = lab.state.projects.suffix(40)
        func choices(_ type: ResearchCategory) -> [EvolutionArchiveChoice] {
            studies.flatMap { study in
                study.assets.filter { $0.category == type && (type != .works || $0.path?.hasSuffix(".html") == true) }.map {
                    .init(researchID: study.id, assetID: $0.id, title: study.title + " ／ " + $0.title)
                }
            }
        }
        return .init(localUsage: router.localSessionUsage, learning: evolutionLearning.state, capability: evolutionCapabilities.state, gate: evolutionGate.presentation(),
                     rows: evolutionVisible ? Array(evolutionRows(verify: true).prefix(80)) : [],
                     notice: evolutionNotice, activity: evolutionActivity,
                     feedbackChoices: evolutionVisible ? choices(.feedback) : [], workChoices: evolutionVisible ? choices(.works) : [])
    }

    func evolutionMayRun() -> Bool {
        !evolutionGate.state.stopped && activeTaskID == nil && !lab.isBusy && !actions.isBusy &&
            !actions.jobs.contains(where: { $0.status == .queued }) &&
            lab.resource?.blocker(lab.currentSettings, running: false, enforcePower: false) == nil
    }

    func reviewEvolutionWhenDue() {
        guard evolutionLearning.state.schedule.enabled, !evolutionGate.state.stopped else { return }
        let now = Date()
        guard let slot = evolutionLearning.state.schedule.latestSlot(now: now, calendar: .current) else { return }
        let ready = evolutionMayRun()
        var row: UUID?
        do {
            if try evolutionLearning.runIfDue(now: now, canRun: ready, rows: evolutionReviewRows(), beforeReview: {
                let id = try evolutionLedger.begin(summary: "定期の活動審査", request: "保存された実績と完了証拠を照合する",
                    requester: "YURA", assignee: "Reflection", requestKey: "scheduled-review/" + slot.ISO8601Format())
                row = id
                try evolutionLedger.transition(id, status: .running)
            }), let row, let review = evolutionLearning.state.reviews.last {
                try evolutionLedger.completeReport(row, text: review.markdown)
            }
        } catch {
            if let row { try? evolutionLedger.transition(row, status: .failed, issue: error.localizedDescription) }
            evolutionNotice = error.localizedDescription
        }
        pushState()
    }

    func proposeAgentChange(_ agent: CollectiveAgent, existing: CollectiveAgent?) throws {
        let prior = try existing.map { try ResearchLab.studioJSON($0) }
        let body = try ResearchLab.studioJSON(AgentEdit(prior: prior, proposed: agent))
        let operation = EvolutionOperation(kind: .configureAgent, target: agent.id, body: body)
        _ = try requestEvolutionApproval(operation, purpose: "担当の登録または役割・権限の変更",
                                         permissions: agent.permissions.map(\.rawValue))
        evolutionNotice = "「進化」で内容を確認できます。"
    }

    func requestIdentity(_ operation: EvolutionOperation) throws {
        let edit = try EvolutionIdentityChange.decode(operation)
        let mode = edit.transferredCoreActive ? "移植した基本指針をローカルで常に使用" : "人格設定の使用は会話の選択に従う"
        _ = try requestEvolutionApproval(operation, purpose: "YURAの人格設定を変更（" + mode + "）", permissions: ["人格設定の変更"])
        evolutionNotice = "「進化」で内容を確認できます。"
    }

    func proposeEvolutionChange(kind: EvolutionOperation.Kind, target: String, current: String,
                                replacement: String, purpose: String, permissions: [String]) {
        do {
            guard kind != .deleteMemory || !current.isEmpty else { throw EvolutionGateError.invalid }
            let body = try ResearchLab.studioJSON(EvolutionEdit(previousDigest: Self.evolutionDigest(current), replacement: replacement))
            let operation = EvolutionOperation(kind: kind, target: target, body: body)
            _ = try requestEvolutionApproval(operation, purpose: purpose, permissions: permissions)
            evolutionNotice = "「進化」で内容を確認できます。"
        } catch { evolutionNotice = error.localizedDescription }
        pushState()
    }

    @discardableResult
    func requestEvolutionApproval(_ operation: EvolutionOperation, purpose: String, permissions: [String]) throws -> UUID {
        let ticket = try evolutionGate.request(operation, requestedBy: "YURA／ローカル操作", purpose: purpose, permissions: permissions)
        let row = try evolutionLedger.begin(summary: purpose, request: "承認ID " + ticket.uuidString,
                                             requester: "利用者", assignee: "YURA", requestKey: "gate/" + ticket.uuidString)
        if evolutionLedger.state.rows.first(where: { $0.id == row })?.status == .queued {
            try evolutionLedger.transition(row, status: .awaitingApproval, next: "提示した操作の本人確認を待つ", approvalID: ticket)
        }
        return ticket
    }

    func exactEvolutionOperation(_ operation: EvolutionOperation) throws -> EvolutionOperation {
        switch operation.kind {
        case .enableSkill:
            guard let id = UUID(uuidString: operation.target) else { throw EvolutionGateError.invalid }
            return .init(kind: operation.kind, target: operation.target, body: try evolutionLearning.approvalBody(id))
        case .activateCapability:
            guard let id = UUID(uuidString: operation.target), let proposal = evolutionCapabilities.proposal(id), proposal.stage == .awaitingApproval else {
                throw EvolutionGateError.changed
            }
            return .init(kind: operation.kind, target: operation.target, body: proposal.approvalBody)
        case .configureAgent:
            let edit = try ScientificJSON.decode(AgentEdit.self, operation.body)
            let current = try collective.agent(edit.proposed.id).map { try ResearchLab.studioJSON($0) }
            guard edit.proposed.id == operation.target, current == edit.prior else { throw EvolutionGateError.changed }
        case .replaceIdentity:
            let edit = try EvolutionIdentityChange.decode(operation)
            var proposed = data
            proposed.personality = edit.replacement
            proposed.transferredCoreActive = edit.transferredCoreActive
            guard let exact = try EvolutionIdentityChange.operation(from: data, to: proposed),
                  exact.body.utf8.elementsEqual(operation.body.utf8) else { throw EvolutionGateError.changed }
        case .deleteMemory:
            guard let id = UUID(uuidString: operation.target) else { throw EvolutionGateError.invalid }
            let edit = try ScientificJSON.decode(EvolutionEdit.self, operation.body)
            let current = try data.memories.first(where: { $0.id == id }).map { try ResearchLab.studioJSON($0) }
            guard let current, Self.evolutionDigest(current) == edit.previousDigest else { throw EvolutionGateError.changed }
        }
        return operation
    }

    func applyEvolutionReceipt(_ receipt: EvolutionGateReceipt) throws {
        let operation = try exactEvolutionOperation(receipt.operation)
        guard operation.body.utf8.elementsEqual(receipt.operation.body.utf8) else { throw EvolutionGateError.changed }
        if operation.kind == .configureAgent {
            let edit = try ScientificJSON.decode(AgentEdit.self, operation.body)
            try collective.configure(edit.proposed, isNew: edit.prior == nil)
            return
        }
        guard let id = UUID(uuidString: operation.target) else { throw EvolutionGateError.changed }
        switch operation.kind {
        case .enableSkill: try evolutionLearning.enableSkill(id, receipt: receipt)
        case .activateCapability: try evolutionCapabilities.activate(id, receipt: receipt)
        case .configureAgent: throw EvolutionGateError.invalid
        case .replaceIdentity:
            let edit = try EvolutionIdentityChange.decode(operation)
            guard persist(identityReceipt: receipt, {
                $0.personality = edit.replacement
                $0.transferredCoreActive = edit.transferredCoreActive
            }) else { throw EvolutionGateError.unavailable }
        case .deleteMemory:
            guard persist({ $0.memories.removeAll { $0.id == id } }) else { throw EvolutionGateError.unavailable }
        }
    }

    func approveEvolution(_ id: UUID) {
        Task { @MainActor [weak self] in
            guard let self, let ticket = evolutionGate.ticket(id) else { return }
            do {
                guard let row = evolutionLedger.state.rows.first(where: { $0.approvalID == id && $0.status == .awaitingApproval }) else {
                    throw EvolutionGateError.unavailable
                }
                let exact = try exactEvolutionOperation(ticket.operation)
                let receipt = try await evolutionGate.claim(id, exact: exact, origin: .localOwnerUI)
                do {
                    try evolutionLedger.transition(row.id, status: .running, approval: .recorded, approvalID: id)
                    try applyEvolutionReceipt(receipt)
                } catch {
                    try? evolutionGate.result(receipt, applied: false)
                    try? evolutionLedger.transition(row.id, status: .failed, issue: error.localizedDescription)
                    throw error
                }
                try evolutionGate.result(receipt, applied: true)
                try evolutionLedger.completeReport(row.id, text: "# 承認された変更\n\n本人確認済みの承認ID \(id)。\n操作 \(exact.kind.rawValue)。\n対象 \(exact.target)。\n")
                evolutionNotice = "承認した変更を反映しました。"
            } catch { evolutionNotice = error.localizedDescription }
            pushState()
        }
    }

    func recordedEvolutionWork(_ title: String, key: String, researchID: UUID? = nil, assignee: String = "Verifier",
                               work: (UUID) throws -> String) throws {
        guard evolutionMayRun() else { throw CollectiveFailure.busy }
        let id = try evolutionLedger.begin(summary: title, request: title, requester: "利用者", assignee: assignee,
                                           requestKey: key, researchID: researchID)
        if evolutionLedger.state.rows.first(where: { $0.id == id })?.status == .completed { return }
        evolutionActivity = title
        defer { evolutionActivity = nil }
        try evolutionLedger.transition(id, status: .running)
        do {
            let proof = try work(id)
            try evolutionLedger.completeReport(id, text: proof)
        } catch {
            try? evolutionLedger.transition(id, status: .failed, issue: error.localizedDescription)
            throw error
        }
    }

    func evolutionMarkup(in study: ResearchProject, asset: ResearchAsset) throws -> EvolutionMarkupEvidence {
        guard asset.category == .works, asset.path?.hasSuffix(".html") == true else { throw EvolutionGateError.invalid }
        return .init(title: asset.title, reference: asset.id.uuidString, html: try lab.archive.artifactText(asset, in: study))
    }

    func handleEvolution(_ action: String, body: [String: Any]) {
        let id = (body["id"] as? String).flatMap(UUID.init(uuidString:))
        let researchID = (body["researchID"] as? String).flatMap(UUID.init(uuidString:))
        let assetID = (body["assetID"] as? String).flatMap(UUID.init(uuidString:))
        evolutionNotice = ""
        do {
            switch action {
            case "evolutionView": evolutionVisible = body["open"] as? Bool == true
            case "evolutionRefresh": evolutionVisible = true
            case "evolutionRecord":
                guard let text = body["text"] as? String, let target = body["target"] as? String else { throw EvolutionGateError.invalid }
                try EvolutionInputGuard.check(text)
                try EvolutionInputGuard.check(target)
                _ = try evolutionLearning.recordFeedback(text: text, target: target, researchID: nil, scope: body["scope"] as? String ?? "once")
            case "evolutionArchiveFeedback":
                guard let researchID, let study = lab.project(researchID),
                      let asset = study.assets.first(where: { $0.id == assetID && $0.category == .feedback }),
                      asset.evidence == .feedback else { throw EvolutionGateError.invalid }
                try EvolutionInputGuard.check(asset.text)
                _ = try evolutionLearning.recordFeedback(text: asset.text, target: study.title, researchID: researchID,
                    scope: body["scope"] as? String ?? "project", assetID: asset.id)
            case "evolutionProposeSkill":
                if let id { _ = try evolutionLearning.proposeSkill(feedbackID: id) }
            case "evolutionVerifySkill":
                guard let id, let skill = evolutionLearning.state.skills.first(where: { $0.id == id }) else { throw EvolutionGateError.invalid }
                let study = skill.researchID.flatMap(lab.project)
                let works = study.map { $0.assets.filter { $0.category == .works && $0.path?.hasSuffix(".html") == true }.sorted { $0.createdAt < $1.createdAt } } ?? []
                try recordedEvolutionWork("操作確認の手順を検証", key: "skill-check/" + id.uuidString + "/" + UUID().uuidString, researchID: study?.id) { _ in
                    let proof: EvolutionSkillVerification
                    if let study, works.count >= 2, let before = works.first, let after = works.last {
                        proof = try evolutionLearning.verifySkill(id, before: evolutionMarkup(in: study, asset: before),
                                                                  after: evolutionMarkup(in: study, asset: after))
                    } else { throw EvolutionLearningError.evidence }
                    return try ResearchLab.studioJSON(proof)
                }
            case "evolutionRequestSkill":
                guard let id else { throw EvolutionGateError.invalid }
                let plan = EvolutionOperation(kind: .enableSkill, target: id.uuidString, body: try evolutionLearning.approvalBody(id))
                _ = try requestEvolutionApproval(plan, purpose: "検証済み手順を登録", permissions: ["保存済みHTMLの静的照合"])
                try evolutionLearning.markSkillApprovalPending(id)
            case "evolutionDisableSkill":
                if let id { try evolutionLearning.disableSkill(id) }
            case "evolutionUseSkill":
                guard let id, let researchID, let study = lab.project(researchID), let asset = study.assets.first(where: { $0.id == assetID }) else {
                    throw EvolutionGateError.invalid
                }
                // Use a stable ID across a repeated click on the same proof.
                let sample = try evolutionMarkup(in: study, asset: asset)
                try recordedEvolutionWork("操作の手がかりを照合", key: "skill-use/\(id)/\(asset.id)/\(Self.evolutionDigest(sample.html))",
                                           researchID: researchID) { task in
                    try ResearchLab.studioJSON(evolutionLearning.inspectWithSkill(id, taskID: task, researchID: researchID, sample: sample))
                }
            case "evolutionReflect":
                try recordedEvolutionWork("活動履歴の自己審査", key: "manual-review/" + UUID().uuidString, assignee: "Reflection") { _ in
                    try evolutionLearning.review(rows: evolutionReviewRows()).markdown
                }
            case "evolutionSchedule":
                guard let enabled = body["enabled"] as? Bool, let hour = body["hour"] as? Int, let minute = body["minute"] as? Int else {
                    throw EvolutionGateError.invalid
                }
                guard !enabled || !evolutionGate.state.stopped else { throw EvolutionGateError.stopped }
                try evolutionLearning.configure(enabled: enabled, hour: hour, minute: minute)
            case "evolutionProposeSpectrum":
                guard researchID == nil || researchID.flatMap(lab.project) != nil else { throw EvolutionGateError.invalid }
                try recordedEvolutionWork("保存研究から周期の測定方法を検討", key: "inquiry/" + (researchID?.uuidString ?? lab.state.projects.last?.id.uuidString ?? "manual"),
                                           researchID: researchID, assignee: "Engineer") { _ in
                    let studies = researchID.flatMap(lab.project).map { [$0] } ?? lab.state.projects
                    let inquiry = try EvolutionInquiry.find(in: studies, archive: lab.archive)
                    if researchID != nil && inquiry == nil {
                        throw EvolutionCapabilityError.noMeasurement
                    }
                    let candidate = try evolutionCapabilities.proposeSpectrum(researchID: inquiry?.studyID, inquiry: inquiry)
                    guard let stored = evolutionCapabilities.proposal(candidate) else { throw EvolutionCapabilityError.unavailable }
                    return try ResearchLab.studioJSON(stored)
                }
            case "evolutionVerifyCapability":
                guard let id, let candidate = evolutionCapabilities.proposal(id) else { throw EvolutionGateError.invalid }
                try recordedEvolutionWork("時系列の周期計測を独立検証", key: "capability-check/" + id.uuidString, researchID: candidate.researchID) { _ in
                    let tested = try evolutionCapabilities.verify(id)
                    guard let proof = tested.verification else { throw EvolutionGateError.invalid }
                    return try ResearchLab.studioJSON(proof)
                }
            case "evolutionRequestCapability":
                guard let id, let candidate = evolutionCapabilities.proposal(id), candidate.stage == .awaitingApproval else { throw EvolutionGateError.invalid }
                _ = try requestEvolutionApproval(.init(kind: .activateCapability, target: id.uuidString, body: candidate.approvalBody),
                    purpose: candidate.name + "を登録", permissions: candidate.requirements)
            case "evolutionDisableCapability":
                if let id { try evolutionCapabilities.deactivate(id) }
            case "evolutionRestoreCapability":
                if let id { try evolutionCapabilities.restore(id) }
            case "evolutionSpectrum":
                guard let id, let samples = body["samples"] as? [Double],
                      (8...256).contains(samples.count), samples.allSatisfy(\.isFinite) else { throw EvolutionGateError.invalid }
                let label = (body["label"] as? String).map { String($0.prefix(120)) } ?? "時系列の周期計測"
                try EvolutionInputGuard.check(label)
                try recordedEvolutionWork("周期計測／" + label, key: "spectrum/" + UUID().uuidString, assignee: "Engineer") { task in
                    try ResearchLab.studioJSON(evolutionCapabilities.runSpectrum(id, samples: samples, task: task.uuidString))
                }
            case "evolutionApprove":
                if let id { approveEvolution(id) }
            case "evolutionReject":
                if let id, let ticket = evolutionGate.ticket(id) {
                    try evolutionGate.reject(id, origin: .localOwnerUI)
                    if ticket.operation.kind == .activateCapability, let candidate = UUID(uuidString: ticket.operation.target) {
                        try evolutionCapabilities.reject(candidate)
                    }
                    if let row = evolutionLedger.state.rows.first(where: { $0.approvalID == id }) {
                        try evolutionLedger.transition(row.id, status: .cancelled, issue: "利用者が却下")
                    }
                }
            case "evolutionStop":
                guard let stopped = body["stopped"] as? Bool else { throw EvolutionGateError.invalid }
                let wasStopped = evolutionGate.state.stopped
                if stopped {
                    let result = Result { try evolutionGate.setStopped(true) }
                    previewTask?.cancel()
                    labPreview.close()
                    if !pendingPrompts.isEmpty {
                        pendingPrompts.removeAll()
                        for index in data.tasks.indices where data.tasks[index].status == .queued {
                            data.tasks[index].status = .cancelled
                            data.tasks[index].activity = "緊急停止で送信を取り消しました。"
                        }
                        _ = persist { _ in }
                    }
                    lab.interruptCurrent()
                    lab.delegation.cancel()
                    if let pending = lab.state.pending { lab.reject(pending.id) }
                    if let pendingApproval { resolveApproval(pendingApproval.id, confirmed: false) }
                    if let activeTaskID { cancel(activeTaskID) }
                    actions.shutdown()
                    voice.cancelInput()
                    voice.stopSpeaking()
                    if case .failure = result {
                        evolutionNotice = "この起動中の処理を停止しました。停止記録の保存に失敗したため、再起動前に保存先を確認してください。"
                        break
                    }
                    try reconcileEvolutionApprovals()
                } else if wasStopped {
                    try evolutionGate.setStopped(false)
                    refreshConnections()
                }
            default: break
            }
        } catch { evolutionNotice = error.localizedDescription }
        pushState()
    }
}
