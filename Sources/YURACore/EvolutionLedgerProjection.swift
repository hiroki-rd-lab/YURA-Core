import CryptoKit
import Foundation

/// Reads existing owners' snapshots; never rewrites them or replays an outstanding operation.
enum EvolutionLedgerProjection {
    static func rows(own: [EvolutionTaskRow], tasks: [YuraTask], actionJobs: [ActionJob], research: ResearchLabState,
                     collective: CollectiveSnapshot, archive: ResearchArchive, workspace: WorkspaceTools,
                     verifyArtifacts: Bool, conversationApproval: UUID?) -> [EvolutionTaskRow] {
        let studies = recent(research.projects, date: \.updatedAt, limit: 48) { ![.completed, .ended].contains($0.stage) }
        let researchRows = studies.map { project($0, state: research, archive: archive, verify: verifyArtifacts) }
        let studyRows = Dictionary(uniqueKeysWithValues: researchRows.map { ($0.id, $0) })
        let team = recent(collective.projects, date: \.updatedAt, limit: 48) { ![.completed, .ended].contains($0.status) }
        let teamTasks = Dictionary(grouping: collective.tasks, by: \.projectID)
        let teamFailures = Dictionary(grouping: collective.messages.filter { $0.kind == .failure && $0.taskID != nil }) { $0.taskID }
        let collectiveRows = team.flatMap { work -> [EvolutionTaskRow] in
            let steps = teamTasks[work.id] ?? []
            return [collectiveProject(work, steps: steps, record: work.researchID.flatMap { studyRows[$0] })] +
                steps.map { collectiveTask($0, researchID: work.researchID, failures: teamFailures[$0.id] ?? []) }
        }
        let actions = recent(actionJobs, date: \.updatedAt, limit: 50) { !$0.status.terminal }.map { action($0, workspace: workspace, verify: verifyArtifacts) }
        let conversations = recent(tasks, date: { date($0.createdAt) }, limit: 36) { $0.status.isPending || $0.id == conversationApproval }
            .map { conversation($0, approval: conversationApproval) }

        var seen = Set<UUID>()
        return (own + actions + researchRows + collectiveRows + conversations)
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.updatedAt == $1.updatedAt ? $0.id.uuidString < $1.id.uuidString : $0.updatedAt > $1.updatedAt }
    }

    private static func recent<T>(_ values: [T], date: (T) -> Date, limit: Int, unfinished: (T) -> Bool) -> [T] {
        let ordered = values.sorted { date($0) > date($1) }
        return ordered.prefix(limit) + ordered.dropFirst(limit).filter(unfinished)
    }

    private static func conversation(_ task: YuraTask, approval: UUID?) -> EvolutionTaskRow {
        let raw = limit(task.prompt, 4_000)
        let delivered = task.status == .completed && !task.response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let status: EvolutionTaskStatus
        if task.id == approval { status = .awaitingApproval }
        else if task.status == .completed { status = task.kind == .chat && delivered ? .completed : .verifying }
        else {
            switch task.status {
            case .queued: status = .queued
            case .running: status = task.engine.external ? .waitingForResponse : .running
            case .failed: status = .failed
            case .cancelled: status = .cancelled
            case .interrupted: status = .interrupted
            case .completed: status = .verifying
            }
        }
        let evidence: [EvolutionTaskEvidence] = delivered ?
            [.init(kind: .deliveredMessage, reference: task.id.uuidString, summary: "チャットに保存された応答。作業成果の証明とは区別。")] : []
        let issue = status == .verifying ? "返答の保存を確認しました。依頼された作業の実行を示す成果物は確認できません。" :
            task.status == .failed ? limit(task.activity, 600) : nil
        return .init(id: task.id, source: .conversation, summary: limit(task.prompt, 140), request: raw, requester: "利用者",
                     assignee: "YURA", status: status, createdAt: date(task.createdAt), updatedAt: date(task.createdAt),
                     next: status == .awaitingApproval ? "送信前に承認を確認" : nil,
                     approval: task.id == approval ? .awaiting : task.engine.external ? .unknown : .notRequired,
                     model: task.model.isEmpty ? nil : task.model, evidence: evidence, issue: issue)
    }

    private static func action(_ job: ActionJob, workspace: WorkspaceTools, verify: Bool) -> EvolutionTaskRow {
        var status: EvolutionTaskStatus
        switch job.status {
        case .queued: status = .queued
        case .planning: status = .running
        case .awaitingApproval: status = .awaitingApproval
        case .running: status = job.steps.contains { $0.status == .running && $0.tool.spec.external } ? .waitingForResponse : .running
        case .verifying: status = .verifying
        case .completed: status = .completed
        case .failed: status = .failed
        case .interrupted: status = .interrupted
        }
        let completed = job.steps.filter { $0.status == .completed }
        let evidence = completed.compactMap { actionEvidence($0, workspace: workspace, verify: verify) }
        var issue = job.error
        if status == .completed && (completed.isEmpty || evidence.count != job.steps.count) {
            status = .verifying
            issue = verify ? "すべての操作について保存ファイルまたは実行記録を確認できません。" : "成果物の現在の状態は未照合です。"
        }
        let approval = job.steps.first { $0.status == .awaitingApproval }
        let history: [EvolutionTaskUpdate] = job.steps.compactMap { step in
            step.endedAt.map { .init(status: step.status == .completed ? .completed : .failed, date: $0, note: step.tool.spec.title) }
        }
        return .init(id: job.id, source: .action, summary: limit(job.goal, 140), request: limit(job.goal, 4_000),
                     requester: job.origin == .researchSynthesis ? "研究室" : "利用者", assignee: "YURA作業ツール", status: status,
                     createdAt: job.createdAt, updatedAt: job.updatedAt, next: limit(job.activity, 600),
                     approval: approval != nil ? .awaiting : job.steps.contains { $0.approvedAt != nil } ? .recorded : .notRequired,
                     approvalID: approval?.id, model: job.model, evidence: evidence, issue: issue,
                     durationSeconds: max(0, job.updatedAt.timeIntervalSince(job.createdAt)),
                     methodFingerprint: job.steps.isEmpty ? nil : job.steps.map(\.tool.rawValue).joined(separator: "/"),
                     history: history)
    }

    private static func actionEvidence(_ step: ActionStep, workspace: WorkspaceTools, verify: Bool) -> EvolutionTaskEvidence? {
        guard let result = step.result, let time = step.endedAt else { return nil }
        if let artifact = result.artifact {
            guard verify, let doc = try? workspace.read(path: artifact.path), doc.sha256 == artifact.sha256, doc.bytes == artifact.bytes else {
                return nil
            }
            return .init(kind: .verifiedFile, reference: doc.path, summary: "作業領域で読み戻した保存資料",
                         sha256: doc.sha256, checkedAt: Date())
        }
        if step.tool.spec.external {
            guard step.approvedAt != nil, let sources = result.sources, !sources.isEmpty,
                  sources.allSatisfy({ $0.url.scheme == "https" && $0.url.host != nil }) else { return nil }
            return .init(kind: .retrievedSources, reference: step.id.uuidString, summary: "承認記録と取得した公開出典 \(sources.count) 件")
        }
        guard result.text != nil else { return nil }
        if step.tool == .directory {
            guard verify, let name = result.text, (try? workspace.list(path: name)) != nil else { return nil }
        }
        return .init(kind: .toolReceipt, reference: step.id.uuidString, summary: step.tool.spec.title + "の保存済み実行記録", checkedAt: time)
    }

    private static func project(_ study: ResearchProject, state: ResearchLabState, archive: ResearchArchive, verify: Bool) -> EvolutionTaskRow {
        let current = state.activeID == study.id
        let pending = state.pending.flatMap { $0.projectID == study.id ? $0 : nil }
        let waiting = pending != nil || current && state.modelApproval != nil
        var status: EvolutionTaskStatus
        switch study.stage {
        case .candidate: status = .queued
        case .awaitingApproval: status = .awaitingApproval
        case .verifying: status = .verifying
        case .completed: status = .completed
        case .paused: status = study.scientific?.awaitingLiterature == true ? .waitingForUser : .interrupted
        case .failed: status = .failed
        case .ended: status = .cancelled
        default: status = .running
        }
        if waiting { status = .awaitingApproval }

        let categories: Set<ResearchCategory> = [.research, .experiment, .verification, .works]
        var evidence: [EvolutionTaskEvidence] = []
        var issue = study.error
        let relevant = study.assets.filter { $0.path != nil && categories.contains($0.category) }.suffix(8)
        let checked = verify && study.stage == .completed ? relevant.filter { (try? archive.artifactURL($0, in: study)) != nil } : []
        evidence = checked.map {
            .init(kind: $0.category == .verification ? .verificationRecord : .verifiedFile,
                  reference: $0.id.uuidString, summary: limit($0.title, 180), sha256: $0.sha256, checkedAt: Date())
        }
        if status == .completed && (checked.isEmpty || checked.count != relevant.count ||
            !checked.contains { [.experiment, .research, .works].contains($0.category) }) {
            status = .verifying
            issue = verify ? "保存成果をアーカイブのハッシュと照合できません。" : "保存成果の現在の状態は未照合です。"
        }
        let failures = study.assets.filter { $0.category == .failedExperiment }
        let history: [EvolutionTaskUpdate] = failures.suffix(6).map {
            .init(status: .failed, date: $0.createdAt, note: limit($0.text, 600))
        }
        let design = verifiedDesign(study, archive: archive, verify: verify)
        let comparisonIssue = design.flatMap { try? StudioMachine($0).comparisonIssue }
        if comparisonIssue != nil && status == .completed { status = .verifying }
        return .init(id: study.id, parentID: study.scientific?.parentID, researchID: study.id, source: .research,
                     summary: study.title, request: limit(study.checkpoint?.topic ?? study.question, 4_000), requester: "研究室",
                     assignee: study.collective == true ? "協調" : "YURA", status: status, createdAt: study.createdAt, updatedAt: study.updatedAt,
                     next: study.checkpoint?.next, approval: waiting ? .awaiting : .unknown,
                     approvalID: pending?.id ?? (current ? state.modelApproval?.id : nil),
                     model: current ? state.progress?.engine?.model : nil, evidence: evidence, issue: issue ?? comparisonIssue,
                     modelCalls: study.runMetrics?.modelCalls, attempts: failures.isEmpty ? nil : failures.count,
                     durationSeconds: study.runMetrics.map { Double($0.elapsedSeconds) },
                     methodFingerprint: method(study, design: design), comparisonIssue: comparisonIssue, history: history)
    }

    static func verifiedDesign(_ study: ResearchProject, archive: ResearchArchive, verify: Bool) -> StudioDesign? {
        guard verify, study.stage == .completed,
              let asset = study.assets.last(where: { source in
                  source.category == .sourceCode && source.path?.hasSuffix(".json") == true &&
                  study.assets.contains { $0.category == .experiment && $0.relatedIDs.contains(source.id) }
              }),
              let content = try? archive.artifactText(asset, in: study),
              let design = try? SimulationStudio.decode(content) else { return nil }
        return design
    }

    private static func method(_ study: ResearchProject, design: StudioDesign?) -> String? {
        if let preset = study.selectedPreset { return "preset:" + preset }
        guard let design else { return nil }
        let equations = design.fields.map { "\($0.id)=\($0.initial)>\($0.advance)" }.joined(separator: "|").filter { !$0.isWhitespace }
        return "formula:" + SHA256.hash(data: Data(equations.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func collectiveProject(_ work: CollectiveProject, steps: [CollectiveTask], record: EvolutionTaskRow?) -> EvolutionTaskRow {
        var status = collectiveStatus(work.status)
        var evidence: [EvolutionTaskEvidence] = []
        var issue = work.reason
        if status == .completed {
            if work.kind == .research, let record, record.status == .completed {
                evidence = record.evidence
            } else if work.kind == .organization, !steps.isEmpty, steps.allSatisfy({ $0.status == .completed }),
                      let verifier = steps.first(where: { $0.key == "verify" && $0.role == .verifier && $0.engine == nil }),
                      let integrated = steps.first(where: { $0.key == "integrate" && $0.role == .orchestrator && $0.engine == nil }),
                      let summary = work.summary, !summary.isEmpty, integrated.output?.hasPrefix(summary) == true,
                      verifier.output?.isEmpty == false {
                evidence = [.init(kind: .verificationRecord, reference: verifier.id.uuidString,
                                  summary: "Verifierによる行の照合と保存済みの統合結果")]
            } else {
                status = .verifying
                issue = "研究成果または独立照合の工程を確認できません。"
            }
        }
        return .init(id: work.id, parentID: work.researchID, researchID: work.researchID, source: .collective,
                     summary: limit(work.goal, 140), request: limit(work.goal, 4_000), requester: "協調の依頼元",
                     assignee: "YURA", status: status, createdAt: work.createdAt, updatedAt: work.updatedAt,
                     next: steps.first { [.queued, .paused, .failed].contains($0.status) }?.title,
                     evidence: evidence, issue: issue, durationSeconds: max(0, work.updatedAt.timeIntervalSince(work.createdAt)))
    }

    private static func collectiveTask(_ task: CollectiveTask, researchID: UUID?,
                                       failures: [CollectiveMessage]) -> EvolutionTaskRow {
        let evidence: [EvolutionTaskEvidence] = task.status == .completed && task.output?.isEmpty == false ?
            [.init(kind: .executionCheckpoint, reference: task.id.uuidString, summary: "協調台帳に保存した担当工程の出力")] : []
        let status = task.status == .completed && evidence.isEmpty ? .verifying : collectiveStatus(task.status)
        // Candidate output after the first line is untrusted data and does not identify the failure reason.
        var history: [EvolutionTaskUpdate] = failures.suffix(6).compactMap { failure in
            guard let reason = failure.content.split(whereSeparator: \.isNewline).first else { return nil }
            return .init(status: .failed, date: failure.createdAt, note: limit(String(reason), 600))
        }
        if status == .failed, let error = task.error, history.last?.date != task.updatedAt {
            history.append(.init(status: .failed, date: task.updatedAt, note: limit(error, 600)))
        }
        return .init(id: task.id, parentID: task.parentTaskID ?? task.projectID, researchID: researchID, source: .collective,
                     summary: task.title, request: limit(task.input, 4_000), requester: "YURA Orchestrator", assignee: task.agentID,
                     status: status, createdAt: task.createdAt, updatedAt: task.updatedAt, dependencies: task.dependencies,
                     model: task.model, evidence: evidence, issue: task.error, modelCalls: task.modelCalls, attempts: task.attempts,
                     durationSeconds: task.elapsedSeconds, methodFingerprint: task.key, history: history)
    }

    private static func collectiveStatus(_ raw: CollectiveStatus) -> EvolutionTaskStatus {
        switch raw {
        case .queued: .queued
        case .running: .running
        case .paused: .interrupted
        case .completed: .completed
        case .failed: .failed
        case .ended: .cancelled
        }
    }

    private static func date(_ milliseconds: Int64) -> Date { Date(timeIntervalSince1970: Double(milliseconds) / 1_000) }

    private static func limit(_ text: String, _ length: Int) -> String { String(text.prefix(length)) }
}
