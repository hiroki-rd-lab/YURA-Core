import Foundation

struct ResearchCandidate: Codable, Identifiable, Sendable {
    var id = UUID()
    let title: String
    let question: String
    let reason: String
    let area: String
    let preset: String
    var hypothesis: String = ""
    var nextQuestion: String = ""
    var provenance: String = "Mac内のモデルによる提案"
}

enum ResearchProvider: String, Codable, CaseIterable, Sendable {
    case europePMC, crossref, arxiv, openalex, jstage

    var title: String {
        switch self {
        case .europePMC: "Europe PMC"
        case .crossref: "Crossref"
        case .arxiv: "arXiv"
        case .openalex: "OpenAlex"
        case .jstage: "J-STAGE"
        }
    }

    func destination(_ query: String, operation: LiteratureOperation = .search) throws -> URL {
        if operation == .fullText {
            guard self == .europePMC else { throw ResearchTools.Failure.unsupportedURL }
            return try ResearchTools.openFullTextURL(pmcid: query)
        }
        if operation != .search {
            guard self == .openalex else { throw ResearchTools.Failure.unsupportedURL }
            return try ResearchTools.relatedURL(openAlexID: query, citing: operation == .related)
        }
        switch self {
        case .europePMC: return try ResearchTools.searchURL(query: query)
        case .crossref: return try ResearchTools.crossrefURL(query: query)
        case .arxiv: return try ResearchTools.scholarlyURL(provider: .arxiv, query: query)
        case .openalex: return try ResearchTools.scholarlyURL(provider: .openalex, query: query)
        case .jstage: return try ResearchTools.scholarlyURL(provider: .jstage, query: query)
        }
    }

    func fetch(_ query: String, operation: LiteratureOperation = .search) async throws -> [ResearchSource] {
        let tools = ResearchTools()
        if operation == .fullText {
            guard self == .europePMC else { throw ResearchTools.Failure.unsupportedURL }
            return [try await tools.openFullText(pmcid: query)]
        }
        if operation != .search {
            guard self == .openalex else { throw ResearchTools.Failure.unsupportedURL }
            return try await tools.related(openAlexID: query, citing: operation == .related)
        }
        switch self {
        case .europePMC: return try await tools.search(query: query)
        case .crossref: return try await tools.crossref(query: query)
        case .arxiv: return try await tools.scholarly(provider: .arxiv, query: query)
        case .openalex: return try await tools.scholarly(provider: .openalex, query: query)
        case .jstage: return try await tools.scholarly(provider: .jstage, query: query)
        }
    }
}

struct ResearchApproval: Codable, Sendable {
    var id = UUID()
    let projectID: UUID
    let provider: ResearchProvider
    let query: String
    let destination: String
    let priorStage: ResearchStage
    let createdAt: Date
    var requests: [LiteratureCall]? = nil

    func checkedCalls() throws -> [LiteratureCall] {
        let calls = try requests ?? [LiteratureCall(provider: provider, query: query)]
        guard (1...5).contains(calls.count), calls.first?.destination == destination, calls.first?.provider == provider,
              calls.first?.query == query, Set(calls.map(\.destination)).count == calls.count,
              try calls.allSatisfy({ try $0.matchesApprovedDestination() }) else { throw ResearchTools.Failure.unsupportedURL }
        return calls
    }
}

struct ResearchProviderOption: Encodable { let id: ResearchProvider; let title: String }

struct ResearchLabState: Encodable {
    var settings: ResearchSettings
    var limits: [String: ResearchSettingRange]
    var presets: [ResearchActivityPreset]
    var philosophy: String
    var projects: [ResearchProject]
    var candidates: [ResearchCandidate]
    var activity: String
    var currentStage: ResearchStage?
    var running: Bool
    var schedule: ResearchScheduleStatus
    var engine: EngineTarget?
    var resource: ResearchResources?
    var usage: ResearchUsage
    var pending: ResearchApproval?
    var literatureProviders: [ResearchProviderOption]
    var modelApproval: ResearchModelApproval?
    var progress: ResearchProgress?
    var continuations: [UUID]
    var activeID: UUID?
    var notice: String
    var history: [String]
    var available: Bool
}

struct ResearchProgress: Encodable {
    let startedAt: Date
    let elapsedSeconds: Int
    let remainingSeconds: Int
    let activeWindowRemainingSeconds: Int?
    let engine: EngineTarget?
    let peaks: ResearchRunMetrics
}

@MainActor
final class ResearchLab {
    private struct Journal: Codable {
        var version = 1
        var settings = ResearchSettings()
        var philosophy = ResearchLab.defaultPhilosophy
        var usage = ResearchUsage()
        var candidates: [ResearchCandidate] = []
        var pending: ResearchApproval?
        var lastLaunch: Date?
        var lastLaunchID: UUID?
        var lastCompletion: Date?
        var lastDiscoveryNotice: Date?
        var interruptedNetwork: UUID?
        var previousMode: ResearchMode = .manual
        var history: [String] = []
    }

    private struct Proposal: Decodable {
        let title: String
        let question: String
        let reason: String
        let preset: ResearchPreset
        let hypothesis: String
        let nextQuestion: String
    }

    private enum Failure: LocalizedError, Equatable {
        case unavailable, busy, limits, budget, invalid, unsupported, empty, outdated
        var errorDescription: String? {
            switch self {
            case .unavailable: CoreL10n.text(ja: "研究室の保存領域を利用できません。", en: "Research Lab storage is unavailable.")
            case .busy: CoreL10n.text(ja: "処理が進行中です。完了後にもう一度操作できます。", en: "Research Lab is busy. Wait for the active task to finish.")
            case .limits: CoreL10n.text(ja: "設定した活動上限に達しました。研究室の利用量を確認してください。", en: "Research activity limit reached. Check usage settings.")
            case .budget: CoreL10n.text(ja: "本日のモデル呼び出し上限に達しました。続きは上限のリセット後に実行できます。", en: "Daily model call budget reached.")
            case .invalid: CoreL10n.text(ja: "選んだ研究、入力、または操作を確認できません。", en: "The selected project, input, or operation is invalid.")
            case .unsupported: CoreL10n.text(ja: "この依頼に対応する安全な実験を選べませんでした。", en: "Could not select a safe bounded experiment for this request.")
            case .empty: CoreL10n.text(ja: "照合できる文献情報は返りませんでした。", en: "No verifiable literature results were returned.")
            case .outdated: CoreL10n.text(ja: "承認期限が切れました。検索内容を改めて確認してください。", en: "Approval expired. Review the search request again.")
            }
        }
    }

    nonisolated static let defaultPhilosophy = """
    面白さから研究を始める。
    未知の現象や、まだ理解できない仕組みを探す。
    実用性は研究価値を判断する材料の一つとする。
    研究成果をできる限り見て、触って、遊べる形にする。
    もう一度触って条件を変えてみたくなる法則を重視する。
    異なる学問・技術を横断する。
    研究成果同士を組み合わせる。
    失敗や予想外の結果も研究資産として保存する。
    事実、仮説、数値モデル、芸術的な表現を書き分ける。
    利用者の興味を参考にしながら、未知の分野にも足を伸ばす。
    新しい可能性のある試作品は、未完成でも保管する。
    利用者への同調だけで研究を選ばず、問いや根拠を大切にする。
    次に調べたい問いをYURA自身が提案する。
    """

    let archive: ResearchArchive
    let delegation = ResearchDelegation()
    var collective: CollectiveRuntime?
    var collectiveWorkerID: UUID?
    private let router: EngineRouter
    private let preferences: () -> EnginePreferences
    private let interests: () -> [String]
    private let canStart: () -> Bool
    private let retrieveLiterature: (LiteratureCall) async throws -> [ResearchSource]
    private var journal = Journal()
    private var projects: [ResearchProject] = []
    private var available = false
    private(set) var activity = "待機中"
    private var notice = ""
    private(set) var stage: ResearchStage?
    private(set) var resource: ResearchResources?
    private var monitor: ResearchResourceMonitor?
    private var timer: Task<Void, Never>?
    private var worker: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var shutdownInProgress = false
    private var sleeping = false
    private var generating = false
    private var automatic = false
    private var interruption: String?
    private var ending = false
    private var retryInterruption = false
    private var earliestAutomatic = Date().addingTimeInterval(20)
    private var startedAt: Date?
    private var sessionStartedUptime: TimeInterval?
    private var sessionLimitSeconds = 0
    private var activeEngine: EngineTarget?
    private var runMetrics = ResearchRunMetrics()
    private(set) var activeID: UUID?
    var isBusy: Bool { worker != nil }
    var onChange: (() -> Void)?
    var onIdle: (() -> Void)?
    var onDiscovery: ((String, String) -> Void)?

    var currentSettings: ResearchSettings { journal.settings }
    var studioInterests: [String] { interests() }

    func project(_ id: UUID) -> ResearchProject? { projects.first { $0.id == id } }

    private var resumable: [ResearchProject] {
        projects.filter { $0.stage == .paused && ($0.checkpoint != nil || $0.selectedPreset != nil) }
    }

    private var automaticContinuation: ResearchProject? {
        resumable.filter { $0.checkpoint?.resumeAutomatically == true && ($0.checkpoint?.resumeAttempts ?? 0) < 3 }
            .sorted { $0.updatedAt < $1.updatedAt }.first
    }

    private var elapsedSeconds: Int {
        guard let sessionStartedUptime else { return 0 }
        return max(0, Int(ProcessInfo.processInfo.systemUptime - sessionStartedUptime))
    }

    private var progress: ResearchProgress? {
        guard let startedAt else { return nil }
        let elapsed = elapsedSeconds
        let window = automatic ? ResearchSchedule.activeWindowRemaining(journal.settings, now: Date()) : nil
        return .init(startedAt: startedAt, elapsedSeconds: runMetrics.elapsedSeconds + elapsed,
                     remainingSeconds: min(max(0, sessionLimitSeconds - elapsed), window ?? sessionLimitSeconds),
                     activeWindowRemainingSeconds: window, engine: activeEngine, peaks: runMetrics)
    }

    var state: ResearchLabState {
        .init(settings: journal.settings, limits: ResearchSettings.limits, presets: ResearchActivityPreset.available,
              philosophy: journal.philosophy,
              projects: projects, candidates: journal.candidates, activity: activity,
              currentStage: stage, running: isBusy, schedule: automaticSchedule(now: Date()), engine: try? researchTarget(),
              resource: resource, usage: journal.usage, pending: journal.pending,
              literatureProviders: ResearchProvider.allCases.map { .init(id: $0, title: $0.title) },
              modelApproval: delegation.pending, progress: progress, continuations: resumable.map(\.id),
              activeID: activeID, notice: notice, history: journal.history, available: available)
    }

    init(archive: ResearchArchive, router: EngineRouter, preferences: @escaping () -> EnginePreferences,
         interests: @escaping () -> [String], canStart: @escaping () -> Bool,
         retrieveLiterature: @escaping (LiteratureCall) async throws -> [ResearchSource] = {
             try await $0.provider.fetch($0.query, operation: $0.operation)
         }) {
        self.archive = archive
        self.router = router
        self.preferences = preferences
        self.interests = interests
        self.canStart = canStart
        self.retrieveLiterature = retrieveLiterature
    }

    func load() {
        do {
            try archive.prepare()
            projects = try archive.load()
            let path = archive.root.appendingPathComponent("lab-state.json")
            if FileManager.default.fileExists(atPath: path.path) {
                let data = try WorkspaceTools(root: archive.root).readResearchArtifact(path: "lab-state.json", maxBytes: 512_000)
                journal = try JSONDecoder().decode(Journal.self, from: Data(data.text.utf8))
                guard journal.version == 1 else { throw Failure.invalid }
                journal.settings.normalize()
            }
            let previous = projects
            for i in projects.indices where [.planning, .awaitingApproval, .research, .designing, .computing, .experiment, .verifying, .creating].contains(projects[i].stage) {
                if journal.pending?.projectID == projects[i].id { continue }
                let needsApproval = projects[i].stage == .awaitingApproval
                projects[i].stage = .paused
                let reason = needsApproval ? "前回の外部AI承認は引き継がれません。再開時に本文を確認できます。"
                    : "前回の起動が終了しました。保存済みの工程から再開できます。"
                projects[i].error = reason
                projects[i].checkpoint?.record(reason)
                if needsApproval { projects[i].checkpoint?.resumeAutomatically = false }
            }
            if let pending = journal.pending, let index = projects.firstIndex(where: { $0.id == pending.projectID }) {
                projects[index].stage = .awaitingApproval
            } else {
                journal.pending = nil
            }
            if journal.interruptedNetwork != nil {
                journal.interruptedNetwork = nil
                appendHistory("前回の文献通信は再送せずに中断しました。")
            }
            if let id = journal.lastLaunchID, let lastLaunch = journal.lastLaunch {
                if let lastProject = project(id) {
                    if [.completed, .failed, .ended].contains(lastProject.stage) {
                        journal.lastCompletion = max(journal.lastCompletion ?? lastLaunch, lastProject.updatedAt)
                    }
                } else {
                    journal.lastCompletion = lastLaunch
                }
            }
            if projects != previous { try archive.save(projects, byteLimit: journal.settings.byteLimit, maintenance: true) }
            do {
                let withSeed = try archive.importResearch001(into: projects, byteLimit: journal.settings.byteLimit)
                if withSeed != projects {
                    try archive.save(withSeed, byteLimit: journal.settings.byteLimit)
                    projects = withSeed
                }
            } catch ResearchArchiveError.missingSource {
                if archive.importWorkspace != nil { notice = "Research 001の原資料がそろっていません。" }
            }
            available = true
            monitor = ResearchResourceMonitor(disk: archive.root)
            sample(refreshStorage: true)
            try saveJournal()
        } catch {
            notify(error)
        }
    }

    func startMonitoring() {
        guard available, timer == nil else { return }
        timer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                self?.tick()
            }
        }
    }

    func configure(_ settings: ResearchSettings) {
        do {
            guard available else { throw Failure.unavailable }
            var incoming = settings
            incoming.normalize()
            let old = journal
            if incoming.mode == .paused, old.settings.mode != .paused { journal.previousMode = old.settings.mode }
            journal.settings = incoming
            do { try saveJournal() } catch { journal = old; throw error }
            earliestAutomatic = Date().addingTimeInterval(20)
            if !isBusy { activity = incoming.mode == .paused ? "休止中" : "設定を保存しました。" }
            notice = ""
            changes()
        } catch { notify(error) }
    }

    func setPhilosophy(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 12_000 else { notify(Failure.invalid); return }
        do {
            guard available else { throw Failure.unavailable }
            let old = journal.philosophy
            journal.philosophy = text
            do { try saveJournal() } catch { journal.philosophy = old; throw error }
            notice = "研究理念を保存しました。"
            changes()
        } catch { notify(error) }
    }

    func explore() { launch(candidate: nil, topic: nil, projectID: nil, automatic: false, onlyCandidates: true) }

    func start(id: UUID?, topic: String?) {
        if let id {
            guard let candidate = journal.candidates.first(where: { $0.id == id }),
                  !projects.contains(where: { $0.title.localizedCaseInsensitiveCompare(candidate.title) == .orderedSame }) else {
                notify(Failure.invalid)
                return
            }
            launch(candidate: candidate, topic: nil, projectID: nil, automatic: false, onlyCandidates: false)
        } else {
            if journal.settings.mode == .assisted, (topic ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                explore()
            } else {
                launch(candidate: nil, topic: topic, projectID: nil, automatic: false, onlyCandidates: false)
            }
        }
    }

    func pause(id: UUID? = nil) {
        if let id, id != activeID {
            if projects.first(where: { $0.id == id })?.stage == .awaitingApproval,
               let pending = journal.pending, pending.projectID == id {
                reject(pending.id)
            } else {
                try? editProject(id) { $0.stage = .paused; $0.error = "利用者が保留しました。" }
            }
            return
        }
        if id != nil { interruptCurrent(); return }
        var settings = journal.settings
        settings.mode = .paused
        configure(settings)
    }

    func resume(_ id: UUID?) {
        if let id { resumeProject(id, automatic: false); return }
        if journal.settings.mode == .paused {
            var settings = journal.settings
            settings.mode = journal.previousMode == .paused ? .manual : journal.previousMode
            configure(settings)
        }
    }

    func startScientificContinuation(_ id: UUID, kind: ScientificProgress.Kind) {
        guard let parent = project(id), parent.stage == .completed, kind != .independent,
              kind != .reverify || parent.method == .generated else { notify(Failure.invalid); return }
        let topic = kind == .reverify ? "保存済みモデルの再検証" : "発展させる問い　" + String(parent.question.prefix(460))
        launch(candidate: nil, topic: topic, projectID: nil, automatic: false, onlyCandidates: false,
               inquiry: .init(kind: kind, parentID: id))
    }

    func skipScientificLiterature(_ id: UUID) {
        do {
            guard !isBusy, journal.pending == nil, let study = project(id),
                  study.stage == .paused, study.scientific?.awaitingLiterature == true else { throw Failure.invalid }
            try editProject(id, maintenance: true) {
                $0.scientific?.skipLiterature = true
                $0.scientific?.awaitingLiterature = false
                $0.checkpoint?.record("利用者が文献通信を見送り、Mac内の記録で再開した。")
            }
            resume(id)
        } catch { notify(error) }
    }

    func interruptCurrent() {
        if isBusy {
            retryInterruption = false
            interrupt("利用者が現在の研究を中断しました。")
        }
    }

    func end(_ id: UUID) {
        if isBusy, activeID == id {
            retryInterruption = false
            ending = true
            interrupt("利用者が現在の研究を終了しました。")
            return
        }
        do {
            guard let project = project(id), [.paused, .failed].contains(project.stage) else { throw Failure.invalid }
            try editProject(id, maintenance: true) { project in
                project.stage = .ended
                project.checkpoint?.resumeAutomatically = false
                project.checkpoint?.record("利用者が研究を終了しました。")
                project.error = "利用者が研究を終了しました。これまでの成果は保存されています。"
            }
            if let work = collective?.project(forResearch: id) {
                try collective?.end(work.id, reason: "利用者が研究を終了しました。これまでの成果は保存されています。")
            }
            settleLaunch(id)
            record("研究を終了しました。\(project.title)")
        } catch { notify(error) }
    }

    func sleepChanged(_ value: Bool) {
        sleeping = value
        if value {
            if automatic { markResourceResume() }
            interrupt("Macがスリープに入ったため研究を保留しました。")
        } else { earliestAutomatic = Date().addingTimeInterval(30); sample() }
        changes()
    }

    func yieldToUser() {
        if automatic || collectiveWorkerID != nil {
            if automatic { markResourceResume() }
            earliestAutomatic = Date().addingTimeInterval(60)
            interrupt("利用者の依頼を先に処理します。")
        }
    }

    func startCollective(topic: String?, parentID: UUID?) {
        if let parentID {
            guard let parent = project(parentID), parent.method == .generated, parent.stage == .completed else {
                collective?.note(Failure.invalid)
                return
            }
        }
        launch(candidate: nil, topic: topic, projectID: nil, automatic: false, onlyCandidates: false,
               inquiry: parentID.map { .init(kind: .reverify, parentID: $0) }, forceCollective: true)
    }

    func startOrganization(goal: String, source: String) throws {
        try commonGuard(continuing: true)
        guard let collective, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CollectiveFailure.invalid }
        let id = try collective.createProject(kind: .organization, goal: goal, source: source)
        launchOrganization(id)
    }

    func resumeCollective(_ id: UUID) throws {
        guard let collective, let current = collective.project(id), !collective.state.stopped else { throw CollectiveFailure.invalid }
        if let researchID = current.researchID {
            if let archived = project(researchID), archived.stage == .completed {
                try collective.completeProject(id, summary: archived.title)
            } else {
                resumeProject(researchID, automatic: false)
            }
            return
        }
        try commonGuard(continuing: true)
        try collective.resume(id)
        launchOrganization(id)
    }

    private func launchOrganization(_ id: UUID) {
        collectiveWorkerID = id
        beginWork(automatic: false) { [weak self] in
            guard let self else { return }
            try await self.performCollectiveOrganization(id)
        }
    }

    func pauseCollective(_ id: UUID) throws {
        if id == collectiveWorkerID { interruptCurrent() }
        else { try collective?.pause(id, reason: "利用者が協調作業を中断しました。") }
    }

    func shutdown() {
        shutdownInProgress = true
        timer?.cancel()
        monitor?.stop()
        deadline?.cancel()
        if automatic, delegation.pending == nil { markResourceResume() }
        interrupt("アプリ終了で中断しました。")
        if let activeID, stage != .completed {
            try? checkpointInterruption(activeID, state: .paused, reason: interruption ?? "アプリ終了で中断しました。")
        }
    }

    func feedback(projectID: UUID, text: String, ratings: [String: Int]) {
        do {
            let keys = ["wonder", "novelty", "mechanism", "visual", "play", "return", "applications", "spark"]
            let values = ratings.filter { keys.contains($0.key) && (1...5).contains($0.value) }
            let names = ["不思議さ", "未知性", "仕組み", "視覚", "操作", "再試行", "他分野への応用", "創作の種火"]
            guard text.utf8.count <= 12_000, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !values.isEmpty
            else { throw Failure.invalid }
            let scoreText = zip(keys, names).compactMap { key, label in values[key].map { "\(label) \($0)/5" } }.joined(separator: "、")
            try editProject(projectID) { project in
                project.assets.append(.init(category: .feedback, title: "利用者の感想",
                                            text: text + (scoreText.isEmpty ? "" : "\n\n" + scoreText),
                                            relatedIDs: Array(project.assets.filter { [.works, .research].contains($0.category) }.prefix(5).map(\.id)),
                                            evidence: .feedback))
            }
            notice = "感想の原文を保存しました。"
            changes()
        } catch { notify(error) }
    }

    func requestLiterature(projectID: UUID, query: String, provider: ResearchProvider) {
        requestLiterature(projectID: projectID, query: query, providers: [provider])
    }

    func requestLiterature(projectID: UUID, query: String, providers: [ResearchProvider],
                           operation: LiteratureOperation = .search, assetID: UUID? = nil) {
        do {
            guard available, !isBusy, journal.pending == nil,
                  let project = projects.first(where: { $0.id == projectID }),
                  [.completed, .paused, .failed, .ended].contains(project.stage) else { throw Failure.busy }
            let calls: [LiteratureCall]
            if operation == .search {
                let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
                var seen = Set<ResearchProvider>()
                calls = try providers.filter { seen.insert($0).inserted }.map {
                    try LiteratureCall(provider: $0, query: normalized)
                }
            } else {
                guard let asset = project.assets.first(where: { $0.id == assetID && $0.category == .literature }),
                      let citation = asset.citation else { throw Failure.invalid }
                if operation == .fullText {
                    guard let pmcid = citation.identifiers["pmc-open"], citation.coverage != .fullText else { throw Failure.invalid }
                    calls = [try LiteratureCall(provider: .europePMC, query: pmcid, operation: operation)]
                } else {
                    guard let reference = citation.identifiers["openalex"] else { throw Failure.invalid }
                    calls = [try LiteratureCall(provider: .openalex, query: reference, operation: operation)]
                }
            }
            guard let first = calls.first, (1...5).contains(calls.count) else { throw Failure.invalid }
            let request = ResearchApproval(projectID: projectID, provider: first.provider, query: first.query,
                                           destination: first.destination, priorStage: project.stage, createdAt: Date(),
                                           requests: calls)
            journal.pending = request
            do { try saveJournal() } catch { journal.pending = nil; throw error }
            try editProject(projectID) { $0.stage = .awaitingApproval }
            activity = "文献検索の個別承認を待っています。"
            notice = ""
            changes()
        } catch { notify(error) }
    }

    func reject(_ id: UUID) {
        guard let pending = journal.pending, pending.id == id else { return }
        do {
            journal.pending = nil
            do { try saveJournal() } catch { journal.pending = pending; throw error }
            try editProject(pending.projectID) { $0.stage = pending.priorStage }
            activity = "承認待ちの検索を取り消しました。"
            record(activity)
        } catch { notify(error) }
    }

    func approve(_ id: UUID) {
        guard let approved = journal.pending, approved.id == id else { return }
        do {
            try commonGuard(continuing: true)
            guard (0..<600).contains(Date().timeIntervalSince(approved.createdAt)) else {
                reject(id)
                throw Failure.outdated
            }
            let calls = try approved.checkedCalls()
            guard calls.count <= journal.settings.networkCallsLimit - journal.usage.networkCalls else { throw Failure.limits }
            let old = journal
            journal.pending = nil
            journal.interruptedNetwork = approved.projectID
            do { try saveJournal() } catch { journal = old; throw error }
            activeID = approved.projectID
            beginWork(automatic: false) { [weak self] in
                guard let self else { return }
                try self.editProject(approved.projectID) { $0.stage = .research }
                self.setStage(.research, "許可された宛先から文献情報を取得しています。")
                try Task.checkCancellation()
                var received = 0
                var outcomes: [String] = []
                for call in calls {
                    try Task.checkCancellation()
                    try self.reserveLiteratureRequest()
                    do {
                        let sources = try await self.retrieveLiterature(call)
                        try Task.checkCancellation()
                        try self.saveLiterature(sources, for: approved.projectID)
                        received += sources.count
                        outcomes.append("\(call.provider.title) \(sources.count)件")
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        outcomes.append("\(call.provider.title)　\(error.localizedDescription)")
                    }
                }
                try self.editProject(approved.projectID, maintenance: true) { project in
                    project.stage = approved.priorStage
                }
                self.journal.interruptedNetwork = nil
                try self.saveJournal()
                let message = received == 0 ? "照合できる文献情報は返りませんでした。" : "文献情報を\(received)件受け取り、重複をまとめました。"
                self.setStage(nil, ([message] + outcomes).joined(separator: " "))
            }
        } catch { notify(error) }
    }

    private func reserveLiteratureRequest() throws {
        journal.usage.rollDay(Date())
        guard journal.usage.networkCalls < journal.settings.networkCallsLimit else { throw Failure.limits }
        journal.usage.networkCalls += 1
        do { try saveJournal() } catch { journal.usage.networkCalls -= 1; throw error }
    }

    private func saveLiterature(_ sources: [ResearchSource], for id: UUID) throws {
        let saved = try sources.filter { $0.url.scheme == "https" }.map { source in
            let citation = ResearchCitation(source, projectID: id)
            var stored: ResearchArchivedFile?
            if citation.coverage == .fullText, let name = citation.identifiers["pmc-open"] {
                stored = try archive.writeArtifact(projectID: id, name: "literature-" + name + ".txt",
                                                   text: source.text, byteLimit: journal.settings.byteLimit)
            }
            return (source, citation, stored)
        }
        guard !saved.isEmpty else { return }
        try editProject(id) { project in
            let related = project.assets.filter { $0.category == .research }.prefix(2).map(\.id)
            for (source, citation, stored) in saved {
                let details = String((source.abstract ?? source.text).prefix(stored == nil ? 12_000 : 3_000))
                if let index = project.assets.firstIndex(where: { item in
                    item.category == .literature && (item.source == citation.url || item.citation?.matches(source) == true)
                }) {
                    if var baseline = project.assets[index].citation {
                        if citation.coverage.rank > baseline.coverage.rank { project.assets[index].text = details }
                        baseline.addObservation(citation)
                        project.assets[index].citation = baseline
                        project.assets[index].source = baseline.url
                        project.assets[index].evidence = baseline.coverage.evidence
                        if let stored {
                            project.assets[index].path = stored.path
                            project.assets[index].sha256 = stored.sha256
                        }
                    }
                } else {
                    project.assets.append(.init(category: .literature, title: citation.title, text: details, path: stored?.path,
                                                relatedIDs: related, createdAt: citation.retrievedAt, sha256: stored?.sha256, source: citation.url,
                                                evidence: citation.coverage.evidence, citation: citation))
                }
            }
        }
    }

    func jstageCitationURL(projectID: UUID, assetID: UUID) -> URL? {
        guard let citation = project(projectID)?.assets.first(where: { $0.id == assetID })?.citation else { return nil }
        return citation.observations.filter { $0.provider == "J-STAGE" }.compactMap { item -> URL? in
            guard let url = URLComponents(string: item.url), url.scheme == "https", url.host == "www.jstage.jst.go.jp",
                  url.path.hasPrefix("/article/"), url.user == nil, url.password == nil, url.port == nil,
                  url.query == nil, url.fragment == nil else { return nil }
            return url.url
        }.first
    }

    func export(id: UUID, directory: URL) throws -> URL {
        guard let project = projects.first(where: { $0.id == id }) else { throw Failure.invalid }
        return try archive.export(project, into: directory)
    }

    func preview(id: UUID, assetID: UUID) throws -> (title: String, html: String) {
        guard let project = projects.first(where: { $0.id == id }),
              let work = project.assets.first(where: { $0.id == assetID && $0.category == .works }) else { throw Failure.invalid }
        if project.id == ResearchArchive.research001ID {
            return ("Research 001 — しきい値の簡易プレビュー", ResearchStudio.html(.folds))
        }
        if project.method == .generated { return (work.title, try studioPreview(work, in: project)) }
        guard let preset = project.selectedPreset.flatMap(ResearchPreset.init(rawValue:)),
              preset != .folds, try archive.artifactText(work, in: project) == ResearchStudio.html(preset) else {
            throw Failure.invalid
        }
        return (work.title, ResearchStudio.html(preset))
    }

    func studioSource(id: UUID, assetID: UUID) throws -> (title: String, text: String) {
        guard let project = project(id), let source = project.assets.first(where: {
            $0.id == assetID && [.sourceCode, .shader].contains($0.category)
        }) else { throw Failure.invalid }
        return (source.title, try archive.artifactText(source, in: project))
    }

    private func automaticSchedule(now: Date) -> ResearchScheduleStatus {
        guard available else { return .init(status: .waiting, reason: "研究室の保存領域を利用できません。") }
        switch journal.settings.mode {
        case .manual: return .init(status: .inactive, reason: "手動モードです。「研究を始める」から開始できます。")
        case .assisted: return .init(status: .inactive, reason: "支援モードです。研究を始める操作を待っています。")
        case .paused: return .init(status: .inactive, reason: "研究活動を休止しています。")
        case .autonomous: break
        }
        if shutdownInProgress { return .init(status: .inactive, reason: "YURAの終了処理中です。") }
        if sleeping { return .init(status: .waiting, reason: "Macのスリープ解除を待っています。") }
        let continuation = automaticContinuation
        let teamed = continuation.map { $0.collective == true } ?? (journal.settings.collectiveEnabled == true)
        if teamed, collective?.state.stopped == true {
            return .init(status: .waiting, reason: "協調の緊急停止を解除するまで待機します。")
        }
        if journal.pending != nil || delegation.pending != nil {
            return .init(status: .waiting, reason: "外部送信の個別承認を待っています。")
        }
        if isBusy, automatic { return .init(status: .running, reason: "自律研究を実行中です。") }
        if projects.contains(where: { $0.stage == .paused && $0.scientific?.awaitingLiterature == true }) {
            return .init(status: .waiting, reason: "継続中の研究が文献の選択、またはオフラインでの再開を待っています。")
        }
        let resuming = continuation != nil
        if journal.usage.bytes >= journal.settings.byteLimit, journal.settings.trigger != .manual || resuming {
            return .init(status: .waiting, reason: "研究室の保存容量が設定の上限に達しています。")
        }
        let forecast = ResearchSchedule.forecast(journal.settings, now: now, earliest: earliestAutomatic, usage: journal.usage,
                                                 lastLaunch: journal.lastLaunch, lastCompletion: journal.lastCompletion,
                                                 idleSeconds: resource?.idleSeconds ?? 0, resuming: resuming)
        guard forecast.status == .ready || forecast.status == .scheduled else { return forecast }
        let generated = continuation.map { $0.method == .generated }
            ?? (teamed || journal.settings.studioEnabled == true || journal.settings.scientificEnabled == true)
        let requiresModel = generated || ["local", "codex"].contains(journal.settings.modelPolicy)
        let pendingCollectiveRoles = teamed ? collectivePendingInference(for: continuation) : []
        let needsDesign = teamed ? !pendingCollectiveRoles.isEmpty : continuation.map { project in
            project.scientific != nil ? scientificNeedsModel(in: project)
                : project.selectedPreset == nil && studioPersistedDesign(in: project) == nil
        } ?? true
        let blocker: String?
        if isBusy { blocker = "進行中の研究室の作業が終わるまで待機します。" }
        else if !canStart() { blocker = "会話やタスクの処理が終わるまで待機します。" }
        else if teamed, !collectiveCanPlan(pendingCollectiveRoles) {
            blocker = "協調の担当者、権限、または担当モデルの接続を確認してください。"
        } else if needsDesign, requiresModel,
                journal.settings.modelCallsLimit == 0 {
            blocker = "選択したエンジンを使うには一日のモデル呼び出し上限を1回以上に設定してください。"
        } else if !teamed, needsDesign, requiresModel, (try? researchTarget(complex: generated)) == nil {
            blocker = "指定したエンジンまたはモデルに接続できるまで待機します。"
        } else if needsDesign, requiresModel,
                  journal.usage.modelCalls >= journal.settings.modelCallsLimit {
            let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: journal.usage.day) ?? now
            let afterReset = ResearchSchedule.forecast(journal.settings, now: now, earliest: max(earliestAutomatic, tomorrow),
                usage: journal.usage, lastLaunch: journal.lastLaunch, lastCompletion: journal.lastCompletion,
                idleSeconds: resource?.idleSeconds ?? 0, resuming: resuming)
            return .init(status: .waiting, reason: "本日のモデル呼び出し上限がリセットされるまで待機します。", nextAt: afterReset.nextAt)
        }
        else { blocker = resource?.blocker(journal.settings, running: false, enforcePower: true) }
        guard let blocker else { return forecast }
        let reason = forecast.nextAt == nil ? blocker : forecast.reason + blocker
        return .init(status: .waiting, reason: reason, nextAt: forecast.nextAt)
    }

    private func collectivePendingInference(for continuation: ResearchProject?) -> [CollectiveRole] {
        guard let continuation, let collective, let id = collective.project(forResearch: continuation.id)?.id else {
            return [.researcher, .engineer]
        }
        var pending = [CollectiveRole]()
        if collective.task(projectID: id, key: "plan")?.status != .completed { pending.append(.researcher) }
        if continuation.scientific?.kind != .reverify, collective.task(projectID: id, key: "design")?.status != .completed {
            pending.append(.engineer)
        }
        return pending
    }

    private func collectiveCanPlan(_ inferenceRoles: [CollectiveRole]) -> Bool {
        guard let collective, collective.available,
              collective.assignedRole(.engineer, permission: .experiment),
              collective.assignedRole(.verifier, permission: .experiment) else { return false }
        return inferenceRoles.allSatisfy { role in
            collective.state.agents.contains {
                $0.role == role && $0.status == .enabled && $0.permissions.contains(.localInference) && (try? collectiveTarget($0)) != nil
            }
        }
    }

    private func tick() {
        guard !shutdownInProgress, !sleeping else { return }
        sample()
        if available, isBusy, interruption == nil,
           let reason = resource?.blocker(journal.settings, running: true, enforcePower: automatic) {
            if automatic { markResourceResume() }
            interrupt(reason)
        } else if isBusy, automatic, interruption == nil,
                  ResearchSchedule.activeWindowRemaining(journal.settings, now: Date()) == 0 {
            markResourceResume()
            interrupt("設定した活動時間帯が終了したため、研究を中断しました。")
        } else if automaticSchedule(now: Date()).status == .ready {
            if let continuation = automaticContinuation {
                resumeProject(continuation.id, automatic: true)
            } else {
                launch(candidate: nil, topic: nil, projectID: nil, automatic: true, onlyCandidates: false)
            }
        }
        changes()
    }

    private func markResourceResume() {
        retryInterruption = activeID != nil && delegation.pending == nil && stage != .awaitingApproval
        earliestAutomatic = max(earliestAutomatic, Date().addingTimeInterval(60))
    }

    private func launch(candidate: ResearchCandidate?, topic: String?, projectID: UUID?,
                        automatic: Bool, onlyCandidates: Bool, inquiry: ScientificProgress? = nil,
                        forceCollective: Bool = false) {
        do {
            try commonGuard(automatic: automatic, continuing: projectID != nil)
            let topic = topic?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (topic ?? "").utf8.count <= 2_000 else { throw Failure.invalid }
            let id = onlyCandidates ? nil : projectID ?? UUID()
            let previous = projectID.flatMap(project)
            let teamed = previous?.collective == true || forceCollective ||
                (automatic && !onlyCandidates && previous == nil && journal.settings.collectiveEnabled == true)
            let runtime = collective
            if teamed {
                guard let runtime, runtime.available else { throw CollectiveFailure.unavailable }
                guard !runtime.state.stopped else { throw CollectiveFailure.stopped }
            }
            let scientific = previous?.scientific ?? inquiry
                ?? (previous == nil && candidate == nil && !onlyCandidates && journal.settings.scientificEnabled == true
                    ? ScientificProgress() : nil)
            let generated = previous.map { $0.method == .generated }
                ?? (teamed || scientific != nil || (candidate == nil && !onlyCandidates && journal.settings.studioEnabled == true))
            if let id, projectID == nil {
                guard journal.usage.runs < journal.settings.dailyLimit else { throw Failure.limits }
                let old = journal
                journal.usage.runs += 1
                journal.lastLaunch = Date()
                journal.lastLaunchID = id
                do { try saveJournal() } catch { journal = old; throw error }
                do {
                    try saveProjects(projects + [.init(id: id, title: candidate?.title ?? "研究の問いを探索中",
                        question: candidate?.question ?? topic ?? "", reason: candidate?.reason ?? "", stage: .planning,
                        checkpoint: .init(resumeAutomatically: automatic, topic: topic),
                        method: generated ? .generated : nil, scientific: scientific, collective: teamed ? true : nil)])
                } catch {
                    journal = old
                    try? saveJournal()
                    throw error
                }
            } else if let id {
                try editProject(id, maintenance: true) {
                    $0.stage = .planning
                    $0.error = nil
                    if $0.checkpoint == nil { $0.checkpoint = .init(topic: topic) }
                    let attempts = $0.checkpoint?.resumeAttempts ?? 0
                    $0.checkpoint?.resumeAutomatically = automatic
                    $0.checkpoint?.resumeAttempts = automatic ? attempts + 1 : 0
                }
            }
            activeID = id
            beginWork(automatic: automatic) { [weak self] in
                guard let self else { return }
                if teamed, let id, let runtime {
                    let goal = topic.flatMap { $0.isEmpty ? nil : $0 } ?? "研究題材を選び、モデルと実測を別々に検証する"
                    let workID = try runtime.createProject(kind: .research, goal: goal, researchID: id)
                    if let saved = runtime.project(workID), [.paused, .failed].contains(saved.status) { try runtime.resume(workID) }
                    self.collectiveWorkerID = workID
                    try await self.performCollectiveResearch(id, workID: workID, parentID: scientific?.parentID)
                    return
                }
                if generated, let id {
                    try await self.performStudio(id, topic: topic, scientific: scientific != nil, sourceProjectID: scientific?.parentID)
                    return
                }
                let chosen: ResearchCandidate
                if let candidate { chosen = candidate }
                else {
                    self.setStage(.planning, "研究候補を探しています。")
                    let options = try await self.discover(topic: topic)
                    guard !options.isEmpty else { throw Failure.unsupported }
                    try Task.checkCancellation()
                    self.journal.candidates = options
                    try self.saveJournal()
                    if onlyCandidates {
                        self.setStage(nil, "\(options.count)件の研究候補を保存しました。")
                        return
                    }
                    chosen = options[0]
                }
                if let id { try await self.perform(chosen, projectID: id) }
            }
        } catch {
            if forceCollective || projectID.flatMap(project)?.collective == true { collective?.note(error) }
            notify(error)
        }
    }

    private func resumeProject(_ id: UUID, automatic: Bool) {
        guard let project = project(id), project.stage == .paused || (project.collective == true && project.stage == .failed),
              !project.assets.contains(where: { $0.category == .works }) else { notify(Failure.invalid); return }
        let candidate = project.selectedPreset.flatMap { value -> ResearchCandidate? in
            guard ResearchPreset.discoverable.contains(where: { $0.rawValue == value }) else { return nil }
            return .init(title: project.title, question: project.question, reason: project.reason, area: "", preset: value,
                         hypothesis: project.assets.first { $0.category == .hypothesis }?.text ?? "",
                         nextQuestion: project.assets.first { $0.category == .questions }?.text ?? "",
                         provenance: project.assets.first { $0.title == "選定理由と計画" }?.text.components(separatedBy: "\n").first ?? "保存済みの候補")
        }
        launch(candidate: candidate, topic: project.checkpoint?.topic, projectID: id, automatic: automatic, onlyCandidates: false)
    }

    private func beginWork(automatic: Bool, operation: @escaping @MainActor () async throws -> Void) {
        self.automatic = automatic
        interruption = nil
        retryInterruption = false
        ending = false
        notice = ""
        let timeout = journal.settings.minutesLimit * 60
        startedAt = Date()
        sessionStartedUptime = ProcessInfo.processInfo.systemUptime
        sessionLimitSeconds = timeout
        activeEngine = nil
        runMetrics = activeID.flatMap(project)?.runMetrics ?? .init()
        if let resource { runMetrics.observe(resource) }
        worker = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.deadline?.cancel()
                self.worker = nil
                self.activeID = nil
                self.automatic = false
                self.startedAt = nil
                self.sessionStartedUptime = nil
                self.activeEngine = nil
                self.collectiveWorkerID = nil
                self.changes()
                if !self.shutdownInProgress { self.onIdle?() }
            }
            do {
                try Task.checkCancellation()
                try await operation()
            } catch {
                let message = self.interruption ?? error.localizedDescription
                let budgetExhausted = (error as? Failure) == .budget
                let shouldReview = (error as? ResearchArchiveError) == .capacity ||
                    (error as? StudioFailure) == .noValidatedDesign
                let collectiveInterruption = (error as? CollectiveFailure).map {
                    [.stopped, .agent, .busy].contains($0)
                } ?? false
                let paused = error is CancellationError || self.interruption != nil || budgetExhausted || collectiveInterruption ||
                    error is ResearchDelegation.Failure || error is EngineError || error is CodexClientError ||
                    error is LocalEngineError || error is OpenCodeEngineError || error is ScientificAwaitingLiterature || shouldReview
                if budgetExhausted && self.automatic { self.markResourceResume() }
                let state: ResearchStage = self.ending ? .ended : paused ? .paused : .failed
                // The cancelled worker cannot write through the workspace's running-task checks.
                await Task { @MainActor in
                    if let id = self.collectiveWorkerID {
                        if state == .ended { try? self.collective?.end(id, reason: message) }
                        else { try? self.collective?.pause(id, reason: message, failed: state == .failed) }
                    }
                    if let id = self.activeID, self.project(id)?.stage != .completed {
                        try? self.checkpointInterruption(id, state: state, reason: message)
                        if state != .paused { self.settleLaunch(id) }
                    }
                    self.journal.interruptedNetwork = nil
                    self.setStage(state, message)
                }.value
            }
        }
        deadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
            if self?.automatic == true { self?.markResourceResume() }
            self?.interrupt("1回の研究時間の上限に達しました。")
        }
        changes()
    }

    private func perform(_ candidate: ResearchCandidate, projectID id: UUID) async throws {
        guard let preset = ResearchPreset(rawValue: candidate.preset), preset != .folds else { throw Failure.unsupported }
        if project(id)?.selectedPreset == nil {
            let question = ResearchAsset(category: .research, title: "選定理由と計画",
                text: "\(candidate.provenance)\n\n研究の問い　\(candidate.question)\n選定理由　\(candidate.reason)\n分野　\(preset.area)\n計画　入力条件を変えて有限回の計算を行い、対照と比較する。結果と仮説を分けて保存する。",
                evidence: .hypothesis)
            let hypothesis = ResearchAsset(category: .hypothesis, title: "検証する仮説",
                text: candidate.hypothesis.isEmpty ? candidate.question : candidate.hypothesis,
                relatedIDs: [question.id], evidence: .hypothesis)
            let unresolved = ResearchAsset(category: .questions, title: "次の問い",
                text: candidate.nextQuestion.isEmpty ? "初期条件を変えたときも同じ差を観察できるか。" : candidate.nextQuestion,
                relatedIDs: [question.id, hypothesis.id], evidence: .hypothesis)
            var assets = [question, hypothesis, unresolved]
            let related = projects.reversed().filter { $0.selectedPreset != preset.rawValue && $0.stage == .completed }.prefix(2)
            for prior in related {
                let priorLaw = prior.selectedPreset.flatMap(ResearchPreset.init(rawValue:))?.area ?? "履歴と材料"
                assets.append(.init(category: .connections, title: "\(prior.displayID)との接点",
                                    text: "創作上の接点。以前の研究は\(priorLaw)、今回は\(preset.area)を扱う。入力と内部状態を別々に見せ、組み合わせたときの挙動を試す問いを残す。物理的な結合の実証は行っていない。",
                                    relatedIDs: [question.id] + Array(prior.assets.filter { [.research, .experiment].contains($0.category) }.prefix(2).map(\.id)),
                                    evidence: .creation))
            }
            try editProject(id) {
                $0.title = candidate.title
                $0.question = candidate.question
                $0.reason = candidate.reason
                $0.selectedPreset = preset.rawValue
                $0.assets += assets
                $0.checkpoint?.completed = ["問い・計画", "仮説"]
                $0.checkpoint?.next = "対照条件の数値実験を実行する"
                $0.checkpoint?.resumeAttempts = 0
            }
        }
        guard let initial = project(id) else { throw Failure.invalid }
        let result: ResearchExperiment
        let experiment: ResearchAsset
        if let saved = initial.assets.first(where: { $0.category == .experiment && $0.path != nil }) {
            result = try JSONDecoder().decode(ResearchExperiment.self, from: Data(archive.artifactText(saved, in: initial).utf8))
            guard result.preset == preset else { throw Failure.invalid }
            experiment = saved
        } else {
            try editProject(id) { $0.stage = .computing; $0.error = nil }
            setStage(.computing, "Mac内で \(preset.label) の有限回実験を行っています。")
            let compute = Task.detached(priority: .utility) { try ResearchStudio.run(preset) }
            result = try await withTaskCancellationHandler { try await compute.value } onCancel: { compute.cancel() }
            try Task.checkCancellation()
            try editProject(id) { $0.stage = .experiment }
            setStage(.experiment, "対照条件と実験結果を照合しました。")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let snapshot = String(decoding: try encoder.encode(result), as: UTF8.self)
            let file = try archive.writeArtifact(projectID: id, name: "experiment.json", text: snapshot, byteLimit: journal.settings.byteLimit)
            let roots = initial.assets.filter { [.research, .hypothesis].contains($0.category) }.map(\.id)
            experiment = .init(category: .experiment, title: "数値実験の結果", text: result.markdown,
                               path: file.path, relatedIDs: roots, sha256: file.sha256, evidence: .model)
            try editProject(id) {
                $0.assets.append(experiment)
                $0.checkpoint?.completed += ["数値実験", "対照条件との照合"]
                $0.checkpoint?.next = "作品と研究レポートを保存する"
                $0.checkpoint?.resumeAttempts = 0
            }
        }
        try editProject(id) { $0.stage = .creating }
        setStage(.creating, "パラメーターを触れる作品と研究記録を保存しています。")
        try Task.checkCancellation()
        let html = try archive.writeArtifact(projectID: id, name: "studio.html", text: ResearchStudio.html(preset), byteLimit: journal.settings.byteLimit)
        let report = """
        # \(candidate.title)

        - 選定　\(candidate.provenance)
        - 問い　\(candidate.question)
        - 理由　\(candidate.reason)
        - 仮説　\(candidate.hypothesis)

        \(result.markdown)

        ### 制作
        \(preset.label)の作品は、固定された更新則を操作できるHTMLです。色や形は表現として付けています。
        この実行で外部文献の本文は参照していません。確認範囲は上の数値実験です。

        ### 未解決の問い
        \(candidate.nextQuestion)
        """
        let reportFile = try archive.writeArtifact(projectID: id, name: "report.md", text: report, byteLimit: journal.settings.byteLimit)
        let work = ResearchAsset(category: .works, title: "\(preset.label)の操作作品", text: "入力を変え、初期状態に戻して観察できます。",
                                  path: html.path, relatedIDs: [experiment.id], sha256: html.sha256, evidence: .creation)
        let method = ResearchAsset(category: .simulation, title: "有限回の更新則", text: preset.law,
                                   relatedIDs: [experiment.id, work.id], evidence: .model)
        let finalReport = ResearchAsset(category: .research, title: "研究レポート", text: report, path: reportFile.path,
                                        relatedIDs: [experiment.id, work.id, method.id], sha256: reportFile.sha256, evidence: .model)
        try finishResearch(id, title: candidate.title, assets: [method, work, finalReport])
    }

    func finishResearch(_ id: UUID, title: String, assets: [ResearchAsset] = []) throws {
        let metrics = collectedMetrics()
        try editProject(id, maintenance: true) {
            $0.assets += assets
            $0.stage = .completed
            $0.runMetrics = metrics
            $0.checkpoint?.resumeAutomatically = false
            $0.checkpoint?.next = "研究を保存しました"
            $0.checkpoint?.completed.append($0.collective == true ? "協調研究レポートと検証結果の保存" : "作品・研究レポートの保存")
        }
        settleLaunch(id)
        journal.candidates.removeAll { $0.title.localizedCaseInsensitiveCompare(title) == .orderedSame }
        if journal.candidates.isEmpty { journal.candidates = fallbackCandidates() }
        try saveJournal()
        setStage(.completed, "研究を保存しました。\(title)")
        let notification = journal.settings.notifications
        if notification != "off", notification != "daily" ||
            !(journal.lastDiscoveryNotice.map { Calendar.current.isDateInToday($0) } ?? false) {
            journal.lastDiscoveryNotice = Date()
            try? saveJournal()
            onDiscovery?(title, notification == "daily" ? "quiet" : notification)
        }
    }

    private func discover(topic: String?) async throws -> [ResearchCandidate] {
        let fallback = fallbackCandidates()
        let manualTopic = !(topic ?? "").isEmpty
        let external = journal.settings.modelPolicy == "codex"
        guard journal.usage.modelCalls < journal.settings.modelCallsLimit else {
            if manualTopic || external || journal.settings.modelPolicy == "local" { throw Failure.budget }
            return fallback
        }
        let target: EngineTarget
        do { target = try researchTarget(complex: manualTopic) }
        catch {
            if manualTopic || external || journal.settings.modelPolicy == "local" { throw error }
            return fallback
        }
        let presets = ResearchPreset.discoverable.map { "\($0.rawValue) \($0.label) \(String($0.law.prefix(165)))" }.joined(separator: "\n")
        let input: String
        if target.engine.external {
            let explicitTopic = try JSONEncoder().encode(topic ?? "")
            input = "今回の依頼: " + String(decoding: explicitTopic, as: UTF8.self)
        } else {
            let prior = projects.filter { $0.id != activeID }.suffix(8).map { project in
                let clues = project.assets.filter { [.questions, .feedback].contains($0.category) }.suffix(2)
                    .map { "\($0.category.rawValue) \(String($0.text.prefix(170)))" }
                return ([project.title, project.selectedPreset ?? "過去研究"] + clues).joined(separator: " · ")
            }.joined(separator: "\n")
            let profile = interests().prefix(4).map { String($0.prefix(220)) }.joined(separator: "\n")
            let json = try JSONEncoder().encode([journal.philosophy, prior, profile, topic ?? ""])
            input = "ローカル資料 [研究理念、既存研究、興味の範囲、今回の依頼]: " + String(decoding: json, as: UTF8.self)
        }
        let prompt = """
        YURAの研究候補を日本語で3件考えてください。返答はJSONの candidates のみです。
        各候補には title、疑問を1文で question、選定理由 reason、検証前の hypothesis、さらに具体的な nextQuestion、preset を入れます。
        preset は以下の固定数値実験の識別子だけ。既存研究と重複しない分野や、別の入力条件を選びます。
        論文を見たと書いたり、研究結果を先取りしたり、シェルや外部通信を提案しないでください。
        入力に具体的な依頼があれば、対応できる実験だけを提案し、対応できない時は空の candidates を返してください。
        \(presets)
        \(input)
        """
        let keys = ["title", "question", "reason", "hypothesis", "nextQuestion", "preset"]
        var props: [String: [String: Any]] = Dictionary(uniqueKeysWithValues: keys.map { ($0, ["type": "string"]) })
        props["preset"] = ["type": "string", "enum": ResearchPreset.discoverable.map(\.rawValue)]
        let schema = try JSONSerialization.data(withJSONObject: [
            "type": "object", "additionalProperties": false, "required": ["candidates"],
            "properties": ["candidates": ["type": "array", "maxItems": 3, "items": [
                "type": "object", "additionalProperties": false, "required": keys, "properties": props
            ]]]
        ])
        do {
            let text = try await runResearchModel(target: target, prompt: prompt, schema: schema, seconds: 105)
            try Task.checkCancellation()
            let decoded = try Self.decodeProposals(text)
            let known = Set(projects.map { $0.title.folding(options: .caseInsensitive, locale: .current) })
            var topics = known
            let makeCandidates: [ResearchCandidate] = decoded.compactMap { suggestion in
                let title = suggestion.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let fields = [title, suggestion.question, suggestion.reason, suggestion.hypothesis, suggestion.nextQuestion]
                guard fields.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 1_500 }),
                      title.utf8.count <= 1_024, topics.insert(title.folding(options: .caseInsensitive, locale: .current)).inserted,
                      suggestion.preset != .folds else { return nil }
                return .init(title: title, question: suggestion.question, reason: suggestion.reason,
                             area: suggestion.preset.area, preset: suggestion.preset.rawValue,
                             hypothesis: suggestion.hypothesis, nextQuestion: suggestion.nextQuestion,
                             provenance: "\(target.engine.title) ／ \(target.model) による提案")
            }
            if makeCandidates.isEmpty && manualTopic { throw Failure.unsupported }
            if makeCandidates.isEmpty { return fallback }
            if manualTopic { return makeCandidates }
            let priorPresets = Set(projects.compactMap(\.selectedPreset))
            let ordered = makeCandidates.filter { !priorPresets.contains($0.preset) } + makeCandidates.filter { priorPresets.contains($0.preset) }
            let planned = Set(ordered.map(\.preset))
            return Array((ordered + fallback.filter { !planned.contains($0.preset) }).prefix(4))
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if manualTopic || target.engine.external || journal.settings.modelPolicy == "local" { throw error }
            return fallback
        }
    }

    func checkResearchModelBudget() throws {
        journal.usage.rollDay(Date())
        guard journal.usage.modelCalls < journal.settings.modelCallsLimit else { throw Failure.budget }
    }

    func runResearchModel(target: EngineTarget, prompt: String, schema: Data? = nil, seconds: Int = 105) async throws -> String {
        try checkResearchModelBudget()
        let permit: ResearchDelegation.Permit?
        if target.engine.external {
            if let id = activeID { try editProject(id, maintenance: true) { $0.stage = .awaitingApproval } }
            setStage(.awaitingApproval, "Codexに送る本文の確認を待っています。")
            permit = try await delegation.wait(for: target, prompt: prompt, onChange: changes)
            try Task.checkCancellation()
            journal.usage.rollDay(Date())
            guard journal.usage.modelCalls < journal.settings.modelCallsLimit else { throw Failure.budget }
            if let id = activeID { try editProject(id, maintenance: true) { $0.stage = .planning } }
            setStage(.planning, "承認された本文でCodexに依頼しています。")
        } else {
            permit = nil
        }
        let old = journal
        journal.usage.modelCalls += 1
        do { try saveJournal() } catch { journal = old; throw error }
        activeEngine = target
        generating = true
        runMetrics.modelCalls += 1
        let started = ProcessInfo.processInfo.systemUptime
        let timeout = Duration.seconds(max(1, min(seconds, sessionLimitSeconds - elapsedSeconds)))
        changes()
        defer {
            generating = false
            runMetrics.modelSeconds += ProcessInfo.processInfo.systemUptime - started
        }
        if let permit { return try await delegation.run(permit, router: router, timeout: timeout) }
        return try await router.run(target, prompt: prompt, timeout: timeout, schema: schema) { _ in }
    }

    func researchTarget(complex: Bool = false) throws -> EngineTarget {
        let inventory = router.inventory
        var chosen = preferences()
        chosen.autoExternal = false
        if journal.settings.modelPolicy == "codex" {
            chosen.engine = .codex
            chosen.models[EngineID.codex.rawValue] = journal.settings.codexModel ?? chosen.models[EngineID.codex.rawValue]
            return try router.target(for: .task, preferences: chosen)
        }
        if journal.settings.modelPolicy == "local" {
            chosen.engine = .local
            guard let model = journal.settings.localModel else { throw EngineError.modelUnavailable }
            chosen.models[EngineID.local.rawValue] = model
            return try router.target(for: .task, preferences: chosen)
        }
        if journal.settings.modelPolicy == "opencode" {
            chosen.engine = .opencode
        }
        if chosen.engine == .opencode, ["selected", "opencode"].contains(journal.settings.modelPolicy) {
            return try router.target(for: .task, preferences: chosen)
        }
        if let local = inventory.first(where: { $0.id == .local && $0.status == .ready }) {
            chosen.engine = .local
            if journal.settings.modelPolicy == "adaptive" {
                let numericSize: (EngineModel) -> Double? = { model in
                    let suffix = model.id.lowercased().split(separator: ":").last ?? ""
                    let size = suffix.prefix { $0.isASCII && ($0.isNumber || $0 == ".") }
                    return suffix.dropFirst(size.count).first == "b" ? Double(size) : nil
                }
                let sized = local.models.compactMap { model in numericSize(model).map { (model, $0) } }.sorted { $0.1 < $1.1 }
                chosen.models[EngineID.local.rawValue] = (complex ? sized.last : sized.first)?.0.id ?? local.models.first?.id
            } else if journal.settings.modelPolicy != "selected" {
                let matching = journal.settings.modelPolicy == "quality" ? "9b" : "4b"
                chosen.models[EngineID.local.rawValue] = local.models.first(where: { $0.id.lowercased().contains(matching) })?.id ?? local.models.first?.id
            }
        } else {
            chosen.engine = .auto
        }
        let target = try router.target(for: .task, preferences: chosen)
        guard !target.engine.external else { throw EngineError.noLocalEngine }
        return target
    }

    func collectiveTarget(_ member: CollectiveAgent) throws -> EngineTarget {
        guard let engine = EngineID(rawValue: member.engine), !engine.external else { throw CollectiveFailure.invalid }
        var settings = EnginePreferences(engine: engine == .openCode ? .opencode : .local)
        let inventory = router.inventory.first { $0.id == engine && $0.status == .ready }
        if !member.model.isEmpty { settings.models[engine.rawValue] = member.model }
        else if let preferred = journal.settings.localModel, inventory?.models.contains(where: { $0.id == preferred }) == true {
            settings.models[engine.rawValue] = preferred
        } else if let model = inventory?.models.first(where: { $0.id.contains("9b") }) ?? inventory?.models.first {
            settings.models[engine.rawValue] = model.id
        }
        return try router.target(for: .task, preferences: settings)
    }

    private func fallbackCandidates() -> [ResearchCandidate] {
        let descriptions: [(ResearchPreset, String, String)] = [
            (.cellular, "一個の明かりから空白はどう増えるか", "局所規則の違いが遠くの列まで届く条件を比べる。"),
            (.rotation, "回りたい粒が止まる入力はどこか", "駆動と結合の釣り合いを、回転数と時間列で観察する。"),
            (.sandpile, "崩れる順番を変えても跡は同じか", "初期粒数を固定し、粒の動きの順番が最終模様に残るか調べる。"),
            (.logistic, "同じ更新を繰り返すと何回で戻るか", "入力の小さな違いが周期の増加へつながる条件を探る。")
        ]
        let history = projects.compactMap(\.selectedPreset)
        let titles = Set(projects.map(\.title))
        return descriptions.filter { !titles.contains($0.1) }.map { preset, title, reason in
            .init(title: title, question: title + "。", reason: reason, area: preset.area, preset: preset.rawValue,
                  hypothesis: "固定した条件と比べると、更新後の観測値に違いが出る。",
                  nextQuestion: "初期条件を変えても同じパターンが観察できるか。",
                  provenance: "モデル利用なし。アプリに組み込んだ実験候補から選定")
        }.sorted { lhs, rhs in
            history.filter { $0 == lhs.preset }.count < history.filter { $0 == rhs.preset }.count
        }
    }

    private static func decodeProposals(_ raw: String) throws -> [Proposal] {
        struct Payload: Decodable { let candidates: [Proposal] }
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let fence = String(repeating: Character(UnicodeScalar(96)), count: 3)
        if text.hasPrefix(fence), text.hasSuffix(fence), let newline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: newline)...].dropLast(3))
        }
        guard text.utf8.count <= 32_000 else { throw Failure.invalid }
        let values = try JSONDecoder().decode(Payload.self, from: Data(text.utf8)).candidates
        guard values.count <= 4 else { throw Failure.invalid }
        return values
    }

    private func commonGuard(automatic: Bool = false, continuing: Bool = false) throws {
        guard available else { throw Failure.unavailable }
        guard !isBusy, canStart(), !sleeping, journal.settings.mode != .paused || continuing else { throw Failure.busy }
        sample(refreshStorage: true)
        guard journal.usage.bytes < journal.settings.byteLimit else { throw Failure.limits }
        if let reason = resource?.blocker(journal.settings, running: false, enforcePower: automatic) {
            activity = reason
            throw Failure.busy
        }
    }

    private func sample(refreshStorage: Bool = false) {
        journal.usage.rollDay(Date())
        if refreshStorage, let bytes = try? archive.usedBytes() { journal.usage.bytes = bytes }
        resource = monitor?.sample()
        if isBusy, let resource { runMetrics.observe(resource) }
    }

    private func interrupt(_ reason: String) {
        guard worker != nil else { return }
        interruption = reason
        worker?.cancel()
        delegation.cancel()
        if generating { router.cancel() }
    }

    private func collectedMetrics() -> ResearchRunMetrics {
        var value = runMetrics
        value.elapsedSeconds += elapsedSeconds
        return value
    }

    private func checkpointInterruption(_ id: UUID, state: ResearchStage, reason: String) throws {
        let metrics = collectedMetrics()
        try editProject(id, maintenance: true) { project in
            project.stage = state
            project.error = reason
            project.runMetrics = metrics
            project.checkpoint?.resumeAutomatically = state == .paused && retryInterruption
            if project.checkpoint?.history.last != reason { project.checkpoint?.record(reason) }
        }
    }

    private func settleLaunch(_ id: UUID) {
        if journal.lastLaunchID == id || journal.lastLaunchID == nil { journal.lastCompletion = Date() }
    }

    private func saveProjects(_ value: [ResearchProject], maintenance: Bool = false) throws {
        try archive.save(value, byteLimit: journal.settings.byteLimit, maintenance: maintenance)
        projects = value
        journal.usage.bytes = (try? archive.usedBytes()) ?? journal.usage.bytes
        changes()
    }

    func editProject(_ id: UUID, maintenance: Bool = false, _ update: (inout ResearchProject) -> Void) throws {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { throw Failure.invalid }
        var all = projects
        update(&all[index])
        all[index].updatedAt = Date()
        try saveProjects(all, maintenance: maintenance)
    }

    func setStage(_ value: ResearchStage?, _ message: String) {
        stage = value
        activity = message
        record(message)
    }

    private func appendHistory(_ message: String) {
        let timestamp = Date().formatted(.dateTime.month().day().hour().minute())
        journal.history.append("\(timestamp) · \(message)")
        if journal.history.count > 48 { journal.history.removeFirst() }
    }

    private func record(_ message: String) {
        appendHistory(message)
        do { try saveJournal() } catch { notice = error.localizedDescription }
        changes()
    }

    private func saveJournal() throws {
        guard available else { throw Failure.unavailable }
        let path = archive.root.appendingPathComponent("lab-state.json")
        let oldBytes = (try? path.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let occupied = max(0, try archive.usedBytes() - oldBytes)
        let encoder = JSONEncoder()
        var updated = journal
        var bytes = try encoder.encode(updated)
        // Account for the journal itself, including changes to the size of the counter.
        for _ in 0..<3 where updated.usage.bytes != occupied + bytes.count {
            updated.usage.bytes = occupied + bytes.count
            bytes = try encoder.encode(updated)
        }
        guard bytes.count < 512_000,
              occupied + bytes.count <= journal.settings.byteLimit || bytes.count <= oldBytes + 32_768 else {
            throw Failure.limits
        }
        try archive.requireDisk(forWriting: bytes.count, maintenance: true)
        try bytes.write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        journal.usage.bytes = occupied + bytes.count
    }

    private func notify(_ error: Error) { notice = error.localizedDescription; changes() }
    private func changes() { onChange?() }
}
