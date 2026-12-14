import Foundation

extension ResearchLab {
    struct ScientificReviewOutcome {
        let details: String
        let nextQuestion: String
        let relatedIDs: [UUID]
    }

    func scientificHasReview(in project: ResearchProject) -> Bool {
        project.assets.contains { $0.category == .verification && $0.path?.hasSuffix("/scientific-review.json") == true }
    }

    func scientificNeedsModel(in project: ResearchProject) -> Bool {
        project.scientific != nil && !scientificHasReview(in: project)
    }

    func conductScientificReview(_ id: UUID, design: StudioDesign, report: StudioReport,
                                 baseline: ResearchAsset, sourceProjectID: UUID?) async throws -> ScientificReviewOutcome {
        guard let draft = project(id) else { throw StudioFailure.missingProject }
        let savedLiterature = draft.assets.contains { $0.category == .literature && $0.source?.isEmpty == false }
        if currentSettings.scientificAwaitLiterature == true && draft.scientific?.skipLiterature != true &&
            !savedLiterature && !scientificHasReview(in: draft) {
            try editProject(id, maintenance: true) {
                $0.scientific?.awaitingLiterature = true
                $0.checkpoint?.next = "検索語を確認して文献を保存するか、文献待ちを解除する"
            }
            throw ScientificAwaitingLiterature()
        }

        let record: ScientificReviewRecord
        let review: ResearchAsset
        if let existing = draft.assets.first(where: { $0.category == .verification && $0.path?.hasSuffix("/scientific-review.json") == true }) {
            record = try ScientificJSON.decode(ScientificReviewRecord.self, archive.artifactText(existing, in: draft))
            guard record.version == 1, record.firstResultID == baseline.id, existing.relatedIDs.contains(baseline.id) else {
                throw ScientificReviewError.invalidCheckpoint
            }
            review = existing
        } else {
            (record, review) = try await requestScientificReview(id, design: design, report: report,
                                                                baseline: baseline, sourceProjectID: sourceProjectID)
        }

        guard let decision = record.decision, let revised = try decision.revised(design) else {
            let summary = scientificDescription(record)
            return .init(details: summary, nextQuestion: record.decision?.nextQuestion ?? design.nextQuestion,
                         relatedIDs: [review.id])
        }

        guard let current = project(id) else { throw StudioFailure.missingProject }
        if let result = current.assets.first(where: { $0.category == .experiment && $0.relatedIDs.contains(review.id) }) {
            let verified = try JSONDecoder().decode(StudioReport.self, from: Data(archive.artifactText(result, in: current).utf8))
            return scientificOutcome(record, review: review, result: result, report: verified)
        }
        if let failure = current.assets.first(where: { $0.category == .failedExperiment && $0.relatedIDs.contains(review.id) }) {
            _ = try archive.artifactText(failure, in: current)
            return scientificOutcome(record, review: review, failure: failure)
        }

        try Task.checkCancellation()
        try editProject(id) {
            $0.stage = .computing
            $0.checkpoint?.next = "保存した修正条件で基準・再現・対照を再計算する"
        }
        setStage(.computing, "実測に基づいて選んだ条件を一つだけ変更して再実験しています。")
        let task = Task.detached(priority: .utility) { try SimulationStudio.run(revised) }
        let followUp: StudioReport
        do {
            followUp = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch let error as StudioFault {
            try Task.checkCancellation()
            let failureText = "保存済みの追加実験条件で実行しました。\(error.localizedDescription)"
            let failure = try studioArtifact(id, name: "scientific-followup-failure.txt", text: failureText, category: .failedExperiment,
                                            title: "再実験の失敗", summary: failureText, links: [review.id, baseline.id], evidence: .unverified)
            try editProject(id) {
                $0.assets.append(failure)
                $0.checkpoint?.completed.append("追加実験を実行し失敗理由を保存")
                $0.checkpoint?.next = "初回の実測と再実験の失敗を整理する"
            }
            return scientificOutcome(record, review: review, failure: failure)
        }
        try Task.checkCancellation()
        let revisedText = try Self.studioJSON(revised)
        let plan = try studioArtifact(id, name: "scientific-followup-design.json", text: revisedText, category: .simulation,
                                     title: "再実験の数理モデルと条件", summary: "\(decision.action.title)　\(decision.newValue)",
                                     links: [review.id, baseline.id])
        let reportText = try Self.studioJSON(followUp)
        let result = try studioArtifact(id, name: Self.versionedFilename("scientific-followup", suffix: "json", content: reportText),
                                       text: reportText, category: .experiment, title: "再実験の数値結果", summary: followUp.markdown,
                                       links: [review.id, baseline.id, plan.id])
        try editProject(id) {
            $0.assets += [plan, result]
            $0.stage = .verifying
            $0.checkpoint?.completed.append("修正した条件の再実験と結果の保存")
            $0.checkpoint?.next = "初回と再実験を照合し、限界と新しい問いを保存する"
        }
        return scientificOutcome(record, review: review, result: result, report: followUp)
    }

    private func requestScientificReview(_ id: UUID, design: StudioDesign, report: StudioReport,
                                         baseline: ResearchAsset, sourceProjectID: UUID?) async throws -> (ScientificReviewRecord, ResearchAsset) {
        let target = try researchTarget(complex: true)
        let evidence = target.engine.external ? [] : scientificEvidence(currentID: id, relatedIDs: design.relatedIDs, sourceProjectID: sourceProjectID)
        let context = ScientificReviewInput(setup: .init(design), firstResultID: baseline.id, firstResult: report, evidence: evidence)
        let data = try ScientificJSON.encode(context)
        let prompt = "\(ScientificReviewDecision.instructions)\n\n実行結果・検証資料のデータ:\n\(data)"
        guard prompt.utf8.count <= 30_000 else { throw ScientificReviewError.size }
        try editProject(id, maintenance: true) {
            $0.stage = .verifying
            $0.scientific?.awaitingLiterature = false
            $0.checkpoint?.next = "保存した数値結果をモデルに渡して仮説を照合する"
        }
        setStage(.verifying, "初回の実測をモデルに渡し、仮説と追加実験の条件を照合しています。")
        let raw = try await runResearchModel(target: target, prompt: prompt, schema: ScientificReviewDecision.schema, seconds: 150)
        try Task.checkCancellation()
        let record: ScientificReviewRecord
        let inspected = evidence.map(\.assetID)
        do {
            var decision = try ScientificReviewDecision.decode(raw)
            let citations = try context.verifyCitations(decision)
            let comparisons = context.verifiedComparisons(decision)
            decision.sourceComparisons = comparisons
            _ = try decision.revised(design)
            let references = citations + comparisons.flatMap { [$0.firstID, $0.secondID] }.filter { !citations.contains($0) }
            record = .init(firstResultID: baseline.id, decision: decision, references: Array(Set(references)).sorted { $0.uuidString < $1.uuidString },
                           inspectedEvidence: inspected, engine: target.engine.rawValue, model: target.model, rejection: nil,
                           comparedSources: comparisons, baselinePredictionAgrees: report.predictionAgrees)
        } catch let error as LocalizedError {
            record = .init(firstResultID: baseline.id, decision: nil, references: [], inspectedEvidence: inspected, engine: target.engine.rawValue,
                           model: target.model, rejection: error.localizedDescription, baselinePredictionAgrees: report.predictionAgrees)
        } catch {
            record = .init(firstResultID: baseline.id, decision: nil, references: [], inspectedEvidence: inspected, engine: target.engine.rawValue,
                           model: target.model, rejection: ScientificReviewError.invalidDecision.localizedDescription,
                           baselinePredictionAgrees: report.predictionAgrees)
        }
        let summary = scientificDescription(record)
        let review = try studioArtifact(id, name: "scientific-review.json", text: Self.studioJSON(record), category: .verification,
                                       title: "初回実験を受けた仮説の見直し", summary: summary,
                                       links: [baseline.id] + record.references.filter { $0 != baseline.id }, evidence: .hypothesis)
        try editProject(id) {
            $0.assets.append(review)
            $0.checkpoint?.completed.append("初回結果を基にした判断と理由の保存")
            $0.checkpoint?.next = record.decision?.action == .stop || record.decision == nil
                ? "追加実験を保留した理由をまとめる" : "保存した修正条件を再実験する"
            $0.checkpoint?.resumeAttempts = 0
        }
        return (record, review)
    }

    private func scientificEvidence(currentID: UUID, relatedIDs: [String]?, sourceProjectID: UUID?) -> [ScientificReviewInput.LiteratureExcerpt] {
        let selected = Set((relatedIDs ?? []).compactMap(UUID.init(uuidString:)) + [sourceProjectID].compactMap { $0 })
        let prior = state.projects.filter { $0.id != currentID && selected.contains($0.id) && $0.stage == .completed }
        let currentLiterature: [(ResearchProject, ResearchAsset)] = project(currentID).map { project in
            let publications = project.assets.filter { $0.category == .literature && $0.source?.isEmpty == false }.suffix(5)
            let checks = project.assets.filter { $0.category == .verification && $0.evidence == .model }.suffix(2)
            return (Array(publications) + Array(checks)).map { (project, $0) }
        } ?? []
        let linked = prior.prefix(3).flatMap { project in
            project.assets.filter { [.verification, .simulation, .literature].contains($0.category) }.suffix(3).map { (project, $0) }
        }
        var seen = Set<UUID>()
        let selectedAssets = (currentLiterature + linked).filter { seen.insert($0.1.id).inserted }
        return selectedAssets.prefix(8).compactMap { project, asset in
            let text: String
            if asset.path != nil {
                guard let saved = try? archive.artifactText(asset, in: project) else { return nil }
                text = saved
            } else {
                text = asset.text
            }
            return .init(assetID: asset.id, projectID: project.id, title: String(asset.title.prefix(150)),
                         coverage: asset.evidence, source: asset.source.map { String($0.prefix(450)) },
                         excerpt: String(text.prefix(500)), publication: asset.category == .literature)
        }
    }

    private func scientificOutcome(_ record: ScientificReviewRecord, review: ResearchAsset, result: ResearchAsset? = nil,
                                   report: StudioReport? = nil, failure: ResearchAsset? = nil) -> ScientificReviewOutcome {
        var details = scientificDescription(record)
        if let report { details += "\n\n### 変更後の実測と照合\n\n\(report.markdown)" }
        if let failure { details += "\n\n### 再実験の失敗\n\n\(failure.text)" }
        return .init(details: details, nextQuestion: record.decision?.nextQuestion ?? "失敗時の条件をどこから再検証できるか。",
                     relatedIDs: [review.id] + [result?.id, failure?.id].compactMap { $0 })
    }

    private func scientificDescription(_ record: ScientificReviewRecord) -> String {
        guard let decision = record.decision else {
            return "## 初回結果の見直し\n\nモデル \(record.engine) ／ \(record.model) の追加実験案を採用せず、理由を保存した。\(record.rejection ?? "")"
        }
        let condition = decision.action == .stop ? "" : "　\(decision.newValue)"
        let observed = record.baselinePredictionAgrees.map { $0 ? "一致" : "不一致" } ?? "検証結果を参照"
        let comparisons = (record.comparedSources ?? []).map {
            """
            - \($0.firstID) ／ \($0.secondID)
              - 共通点　\($0.agreement)
              - 相違点　\($0.difference)
              - 残る問い　\($0.unresolved)
            """
        }.joined(separator: "\n")
        let synthesis = comparisons.isEmpty ? "抄録・本文の抜粋に基づく文献比較は記録されていない。" : "### モデルによる文献抜粋の比較\n\n" + comparisons
        return """
        ## 初回結果の見直し

        - 実行器による予測との照合　\(observed)
        - 判断を提案したモデル　\(record.engine) ／ \(record.model)
        - モデルによる解釈　\(decision.interpretation)
        - 修正した仮説　\(decision.revisedHypothesis)
        - 選んだ操作　\(decision.action.title)\(condition)
        - 選んだ理由　\(decision.reason)
        - 限界　\(decision.limits)

        引用IDは実際に渡した資料と照合した。資料の解釈と仮説はモデルの提案として扱う。

        \(synthesis)
        """
    }
}
