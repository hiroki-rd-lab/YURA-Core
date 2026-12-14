import Foundation

@main
@MainActor
enum ScientificExplorationMacSmoke {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count >= 3 else { throw Failure(message: "Pass --prepare, --offline, --approve or --reverify, then an isolated archive path.") }
        let root = URL(fileURLWithPath: args[2], isDirectory: true)
        let archive = ResearchArchive(root: root)
        let router = EngineRouter([OllamaEngine(service: OllamaService())])
        await router.refresh(.local)
        guard let model = router.inventory.first(where: { $0.id == .local })?.models.first(where: { $0.id.contains("9b") }) else {
            throw Failure(message: "Configured standalone Mac Ollama has no 9B model.")
        }
        let lab = ResearchLab(archive: archive, router: router, preferences: { .init() }, interests: { [] }, canStart: { true })
        lab.load()
        defer { lab.shutdown() }
        lab.startMonitoring()
        switch args[1] {
        case "--prepare":
            var settings = lab.state.settings
            settings.mode = .autonomous
            settings.trigger = .interval
            settings.startHour = 0
            settings.endHour = 24
            settings.intervalMinutes = 1
            settings.dailyLimit = 1
            settings.modelCallsLimit = 5
            settings.networkCallsLimit = 2
            settings.minutesLimit = 5
            settings.allowBattery = true
            settings.modelPolicy = "local"
            settings.localModel = model.id
            settings.scientificEnabled = true
            settings.scientificAwaitLiterature = true
            settings.notifications = "off"
            lab.configure(settings)
            try await wait("autonomous baseline is saved and awaiting literature", lab: lab, seconds: 190) {
                lab.state.projects.last?.stage == .paused && lab.state.projects.last?.scientific?.awaitingLiterature == true && !lab.isBusy
            }
            guard let study = lab.state.projects.last, let query = study.scientific?.queries.first(where: { $0.language == .english }),
                  let japanese = study.scientific?.queries.first(where: { $0.language == .japanese }) else {
                throw Failure(message: "Missing the model's search terms.")
            }
            lab.requestLiterature(projectID: study.id, query: query.text, providers: [.arxiv, .openalex])
            guard let pending = lab.state.pending, let calls = pending.requests, calls.count == 2,
                  lab.state.usage.networkCalls == 0 else { throw Failure(message: "Unexpected requests or network use.") }
            print("STUDY \(study.id) \(study.title)")
            print("QUERY EN \(query.text)")
            print("QUERY JA \(japanese.text)")
            print("APPROVAL \(pending.id)")
            calls.forEach { print("DESTINATION \($0.provider.rawValue) \($0.destination)") }
        case "--offline", "--approve":
            guard let pending = lab.state.pending,
                  lab.project(pending.projectID)?.scientific?.awaitingLiterature == true else {
                throw Failure(message: "The durable checkpoint and unsent search approval were not restored.")
            }
            lab.approve(UUID())
            guard lab.state.usage.networkCalls == 0, lab.state.pending?.id == pending.id else {
                throw Failure(message: "Wrong approval ID dispatched.")
            }
            if args[1] == "--approve" {
                guard args.count == 5, UUID(uuidString: args[3]) == pending.id, args[4] == pending.query else {
                    throw Failure(message: "Pass the externally approved request ID and exact query.")
                }
                _ = try pending.checkedCalls()
                lab.approve(pending.id)
                guard lab.state.pending == nil else {
                    throw Failure(message: "No communication started: " + lab.state.notice + " " + lab.state.activity)
                }
                try await wait("external requests settled", lab: lab) { !lab.isBusy && lab.state.pending == nil }
                guard lab.state.usage.networkCalls == 2,
                      let study = lab.project(pending.projectID),
                      !study.assets.filter({ $0.citation != nil }).isEmpty else {
                    throw Failure(message: "No verified citation returned. Activity: " + lab.state.activity)
                }
                print("PASS exact cross-search approved and persisted")
                for asset in study.assets where asset.citation != nil {
                    print("LITERATURE \(asset.citation!.coverage.rawValue) \(asset.title) \(asset.source ?? "")")
                }
                lab.resume(pending.projectID)
            } else {
                lab.reject(pending.id)
                lab.skipScientificLiterature(pending.projectID)
                guard lab.state.usage.networkCalls == 0 else { throw Failure(message: "Offline path recorded outbound traffic.") }
            }
            try await verifyCompleted(pending.projectID, lab: lab)
        case "--reverify":
            guard args.count == 4, let parent = UUID(uuidString: args[3]), lab.project(parent)?.stage == .completed else {
                throw Failure(message: "Need a completed parent ID.")
            }
            var settings = lab.state.settings
            settings.mode = .manual
            settings.dailyLimit = max(settings.dailyLimit, lab.state.usage.runs + 1)
            settings.scientificAwaitLiterature = false
            lab.configure(settings)
            lab.startScientificContinuation(parent, kind: .reverify)
            guard let child = lab.state.activeID, child != parent, lab.project(child)?.scientific?.parentID == parent else {
                throw Failure(message: "Reverification did not create a separate linked study.")
            }
            try await verifyCompleted(child, lab: lab, requireFollowUp: false)
        default:
            throw Failure(message: "Unknown test phase.")
        }
    }

    private static func wait(_ label: String, lab: ResearchLab, seconds: Int = 150, condition: () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(seconds))
        while ContinuousClock.now < end {
            if condition() { return }
            if !lab.isBusy, let project = lab.state.projects.last, project.stage == .failed {
                throw Failure(message: project.error ?? "Research failed.")
            }
            if !lab.isBusy, let project = lab.state.projects.last, project.stage == .paused,
               project.scientific?.awaitingLiterature != true {
                throw Failure(message: project.error ?? "Research paused before completing the expected stage.")
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw Failure(message: label + ". " + lab.state.activity + " " + lab.state.notice)
    }

    private static func verifyCompleted(_ id: UUID, lab: ResearchLab, requireFollowUp: Bool = true) async throws {
        try await wait("study completes", lab: lab) { !lab.isBusy && lab.project(id)?.stage == .completed }
        guard let final = try lab.archive.load().first(where: { $0.id == id }),
              let review = final.assets.first(where: { $0.path?.hasSuffix("scientific-review.json") == true }),
              final.assets.contains(where: { $0.category == .questions }) else {
            throw Failure(message: "The continuation did not save a decision and a new question.")
        }
        let result = try JSONDecoder().decode(ScientificReviewRecord.self, from: Data(lab.archive.artifactText(review, in: final).utf8))
        if requireFollowUp {
            guard let decision = result.decision,
                  final.assets.contains(where: { $0.category == .experiment && $0.relatedIDs.contains(review.id) }) else {
                throw Failure(message: "No additional numeric experiment. Review: \(result.rejection ?? result.decision?.reason ?? "unknown")")
            }
            print("FOLLOW-UP \(decision.action.rawValue) \(decision.newValue) \(decision.revisedHypothesis)")
        }
        print("STUDY COMPLETED \(final.id) \(final.title)")
        if let metrics = final.runMetrics {
            print("METRICS calls=\(metrics.modelCalls) modelSeconds=\(metrics.modelSeconds) cpu=\(metrics.cpuPeakPercent ?? -1) ram=\(metrics.memoryPeakMB ?? -1) app=\(metrics.processMemoryPeakMB ?? -1) samples=\(metrics.samples)")
        }
    }
}
