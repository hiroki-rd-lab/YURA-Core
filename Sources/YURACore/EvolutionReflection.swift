import Foundation

struct EvolutionReflectionSchedule: Codable {
    var enabled = false
    var hour = 20
    var minute = 0
    var enabledSince: Date?
    var lastRunAt: Date?
    var lastScheduledAt: Date?
    var lastScheduledRunAt: Date?
    var nextAt: Date?
    var pendingSince: Date?
    var deferReason: String?

    func latestSlot(now: Date, calendar: Calendar) -> Date? {
        guard enabled, let since = enabledSince, let today = slot(on: now, calendar: calendar),
              lastScheduledRunAt.map({ !calendar.isDate(now, inSameDayAs: $0) }) ?? true else { return nil }
        let latest: Date?
        if today <= now {
            latest = today
        } else {
            latest = calendar.date(byAdding: .day, value: -1, to: now).flatMap { slot(on: $0, calendar: calendar) }
        }
        guard let latest, latest >= since, lastScheduledAt.map({ latest > $0 }) ?? true else { return nil }
        return latest
    }

    func upcoming(now: Date, calendar: Calendar) -> Date? {
        guard enabled, let today = slot(on: now, calendar: calendar) else { return nil }
        if today > now, lastScheduledRunAt.map({ !calendar.isDate(now, inSameDayAs: $0) }) ?? true { return today }
        return calendar.date(byAdding: .day, value: 1, to: now).flatMap { slot(on: $0, calendar: calendar) }
    }

    private func slot(on date: Date, calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date, matchingPolicy: .nextTime)
    }
}

struct EvolutionReflectionFinding: Codable, Identifiable {
    enum Kind: String, Codable { case incomplete, overdue, approval, failed, methodReuse, feedback, evidence, invalidComparison }
    enum Severity: String, Codable { case high, normal, information }

    var id = UUID()
    let kind: Kind
    let title: String
    let detail: String
    let taskIDs: [UUID]
    var feedbackIDs: [UUID] = []
    let severity: Severity
    let suggestion: String
}

struct EvolutionReflectionReport: Codable, Identifiable {
    enum Trigger: String, Codable { case manual, scheduled }

    var id = UUID()
    let ranAt: Date
    let scheduledFor: Date?
    let trigger: Trigger
    let previousAt: Date?
    let reviewedCount: Int
    let findings: [EvolutionReflectionFinding]
    let councilIDs: [UUID]
    var modelCalls = 0
    let recordedTaskModelCalls: Int?
    let measuredTaskSeconds: Double?
    let limitations: String

    var markdown: String {
        let details = findings.map { finding in
            let references = (finding.taskIDs + finding.feedbackIDs).map(\.uuidString).joined(separator: "、")
            return "- **\(finding.title)**　\(finding.detail)\n  - 次の確認　\(finding.suggestion)\n  - 記録ID　\(references)"
        }.joined(separator: "\n")
        return """
        # 活動の自己審査

        審査日時　\(ranAt.ISO8601Format())
        対象　\(reviewedCount)件
        審査自身の推論呼び出し　\(modelCalls)回

        \(findings.isEmpty ? "新しい改善候補はありません。" : details)

        ## 審査範囲

        \(limitations)
        """
    }
}

struct EvolutionCouncilReport: Codable, Identifiable {
    struct Attempt: Codable {
        let date: Date
        let reason: String
    }

    struct Assessment: Codable {
        let reviewer: String
        let conclusion: String
        let evidence: String
    }

    var id = UUID()
    let taskID: UUID
    let title: String
    let createdAt: Date
    let attempts: [Attempt]
    let assessments: [Assessment]
    let disagreement: String
    let recommendation: String
    let externalNeeded: Bool
    let key: String
}

extension EvolutionLearning {
    func configure(enabled: Bool, hour: Int, minute: Int, now: Date = Date(), calendar: Calendar = .current) throws {
        guard (0...23).contains(hour), (0...59).contains(minute) else { throw EvolutionLearningError.invalid }
        var schedule = state.schedule
        guard (schedule.enabled, schedule.hour, schedule.minute) != (enabled, hour, minute) else { return }
        schedule.enabled = enabled
        schedule.hour = hour
        schedule.minute = minute
        schedule.enabledSince = enabled ? now : nil
        schedule.pendingSince = nil
        schedule.deferReason = nil
        schedule.nextAt = schedule.upcoming(now: now, calendar: calendar)
        try change { $0.schedule = schedule }
    }

    /// Runs at most one missed occurrence. A stopped or busy host can defer it without replaying work.
    @discardableResult
    func runIfDue(now: Date = Date(), canRun: Bool, rows: @autoclosure () -> [EvolutionTaskRow],
                  calendar: Calendar = .current, beforeReview: () throws -> Void = {}) throws -> Bool {
        let schedule = state.schedule
        guard let due = schedule.latestSlot(now: now, calendar: calendar) else { return false }
        if !canRun {
            if schedule.pendingSince != due {
                try change {
                    $0.schedule.pendingSince = due
                    $0.schedule.nextAt = due
                    $0.schedule.deferReason = "ほかの作業、資源、または停止状態を確認しています。"
                }
            }
            return false
        }
        try beforeReview()
        _ = try storeReview(rows: rows(), now: now, scheduledFor: due, calendar: calendar)
        return true
    }

    @discardableResult
    func review(rows: [EvolutionTaskRow], now: Date = Date(), calendar: Calendar = .current) throws -> EvolutionReflectionReport {
        try storeReview(rows: rows, now: now, scheduledFor: nil, calendar: calendar)
    }

    private func storeReview(rows: [EvolutionTaskRow], now: Date, scheduledFor: Date?,
                             calendar: Calendar) throws -> EvolutionReflectionReport {
        let since = state.reviews.last?.ranAt
        let snapshot = Array(rows.sorted { $0.updatedAt > $1.updatedAt }.prefix(256))
        let failures = snapshot.filter { row in
            row.history.contains { $0.status == .failed && Self.within($0.date, since: since, now: now) }
        }
        let reviewed = snapshot.filter { row in
            Self.within(row.updatedAt, since: since, now: now) ||
                row.dueAt.map { !row.status.closed && Self.within($0, since: since, now: now) } == true ||
                failures.contains { $0.id == row.id }
        }
        let freshFeedback = state.feedback.filter { Self.within($0.recordedAt, since: since, now: now) }
        let findings = Self.findings(in: reviewed, context: snapshot, feedback: freshFeedback, now: now)
        let council = Self.council(in: reviewed, existing: state.councils, now: now)
        // Research rows include any child work. Count standalone collective steps only when no research aggregate exists.
        let measured = reviewed.filter { row in
            row.source == .research || (row.source == .collective && row.researchID == nil && row.methodFingerprint != nil)
        }
        let calls = measured.compactMap(\.modelCalls).filter { (0...100_000).contains($0) }
        let seconds = measured.compactMap(\.durationSeconds).filter { $0.isFinite && $0 >= 0 }
        let result = EvolutionReflectionReport(ranAt: now, scheduledFor: scheduledFor,
            trigger: scheduledFor == nil ? .manual : .scheduled, previousAt: since, reviewedCount: reviewed.count,
            findings: findings, councilIDs: council.map(\.id),
            recordedTaskModelCalls: calls.isEmpty ? nil : calls.reduce(0, +),
            measuredTaskSeconds: seconds.isEmpty ? nil : seconds.reduce(0, +),
            limitations: "台帳の直近256行までを対象にしたSwiftの照合。失敗理由、期限、保存資料、実装された手法の記録を参照する。トークン、費用、利用者満足度は今回の審査では測定しない。改善案は確認用に保存し、自動適用や再実行は行わない。")
        try change { data in
            data.reviews.append(result)
            data.reviews = Array(data.reviews.suffix(200))
            data.councils += council
            data.schedule.lastRunAt = now
            if let scheduledFor {
                data.schedule.lastScheduledAt = scheduledFor
                data.schedule.lastScheduledRunAt = now
                data.schedule.pendingSince = nil
                data.schedule.deferReason = nil
                data.schedule.nextAt = data.schedule.upcoming(now: now, calendar: calendar)
            }
        }
        return result
    }
}

private extension EvolutionLearning {
    static func within(_ date: Date, since: Date?, now: Date) -> Bool {
        date <= now && (since.map { date > $0 } ?? true)
    }

    static func findings(in recent: [EvolutionTaskRow], context: [EvolutionTaskRow],
                         feedback: [EvolutionFeedback], now: Date) -> [EvolutionReflectionFinding] {
        var result = [EvolutionReflectionFinding]()
        let flawed = recent.filter { $0.source == .research && $0.comparisonIssue != nil }
        if let first = flawed.first, let detail = first.comparisonIssue {
            result.append(.init(kind: .invalidComparison, title: "比較条件が観測値に届かない研究",
                detail: "\(flawed.count)件。例「\(first.summary.prefix(80))」\(detail)",
                taskIDs: Array(flawed.prefix(8).map(\.id)), severity: .high,
                suggestion: "元の記録は保存し、実際の式に係数が反映されているか確認する。条件差がゼロでも仮説の反証には使わない。"))
        }
        let overdue = recent.filter { row in !row.status.closed && row.dueAt.map { $0 <= now } == true }
        add(&result, overdue, kind: .overdue, title: "期限を過ぎた未完了の作業", severity: .high,
            suggestion: "台帳で依頼元と残作業を確認し、期限を再設定するか保留を選ぶ。")
        let failed = recent.filter { $0.status == .failed || $0.history.contains { $0.status == .failed } }
        add(&result, failed, kind: .failed, title: "失敗や修正が記録された作業", severity: .high,
            suggestion: "失敗時の入力と工程を比較する。同じ理由の失敗を繰り返す場合はCouncilの記録を参照する。")
        let incomplete = recent.filter {
            [.waitingForUser, .waitingForResources, .interrupted, .onHold, .waitingForResponse].contains($0.status)
        }
        add(&result, incomplete, kind: .incomplete, title: "作業が進むための条件が残っている", severity: .normal,
            suggestion: "本人待ち、外部応答待ち、中断、資源待ちを区別し、台帳に保存された次の工程を確認する。")
        add(&result, recent.filter { $0.status == .awaitingApproval }, kind: .approval,
            title: "本人の承認を待っている作業", severity: .normal,
            suggestion: "元の承認画面を参照する。承認待ちのまま実行や再試行は行わない。")
        add(&result, recent.filter { $0.status == .verifying && $0.issue != nil && $0.evidence.isEmpty },
            kind: .evidence, title: "完了を裏づける成果が未確認", severity: .normal,
            suggestion: "成果物の実在、ハッシュ、再実行に使う条件を照合する。")
        let updated = Set(recent.filter { $0.source == .research }.map(\.id))
        let studyGroups = Dictionary(grouping: context.filter {
            $0.source == .research && $0.parentID == nil && $0.status == .completed && $0.methodFingerprint != nil
        }, by: { $0.methodFingerprint ?? "" })
        let reuse = studyGroups.values.filter { $0.count > 1 && $0.contains { updated.contains($0.id) } }
            .flatMap { $0 }.sorted { $0.id.uuidString < $1.id.uuidString }
        add(&result, reuse, kind: .methodReuse, title: "同一手法の研究がある", severity: .information,
            suggestion: "目的、条件、出力、操作を比較し、適切な再利用か新しい手法の必要性を確認する。追試は重複候補から除外した。")
        if !feedback.isEmpty {
            result.append(.init(kind: .feedback, title: "新しい利用者の指摘",
                                detail: "\(feedback.count)件の原文と適用範囲を保存済み。",
                                taskIDs: Array(feedback.compactMap(\.researchID).prefix(6)),
                                feedbackIDs: Array(feedback.prefix(6).map(\.id)), severity: .normal,
                                suggestion: "該当する成果と発生条件を読み戻し、類似作業で検証できる手順を候補にする。"))
        }
        return Array(result.prefix(5))
    }

    static func add(_ output: inout [EvolutionReflectionFinding], _ rows: [EvolutionTaskRow],
                    kind: EvolutionReflectionFinding.Kind, title: String, severity: EvolutionReflectionFinding.Severity,
                    suggestion: String) {
        guard !rows.isEmpty else { return }
        output.append(.init(kind: kind, title: title, detail: "台帳に\(rows.count)件を確認。",
                            taskIDs: Array(rows.prefix(8).map(\.id)), severity: severity, suggestion: suggestion))
    }

    static func council(in rows: [EvolutionTaskRow], existing: [EvolutionCouncilReport], now: Date) -> [EvolutionCouncilReport] {
        guard existing.count < 500 else { return [] }
        var seen = Set(existing.map(\.key))
        var reports = [EvolutionCouncilReport]()
        for row in rows where reports.count < min(2, 500 - existing.count) {
            let failed = row.history.filter { $0.status == .failed && $0.date <= now && !looksSensitive($0.note) }
            let groups = Dictionary(grouping: failed, by: { normalize($0.note) })
            for (reason, history) in groups.sorted(by: { $0.key < $1.key }) where !reason.isEmpty {
                let attempts = Array(Set(history.map(\.date))).sorted()
                let key = row.id.uuidString + ":" + hash(reason)
                guard attempts.count >= 2, seen.insert(key).inserted else { continue }
                let references = row.evidence.filter { [.verificationRecord, .verifiedFile].contains($0.kind) }.count
                let raw = history.first?.note ?? reason
                let recovery = row.status == .completed
                reports.append(.init(taskID: row.id, title: "同じ作業の失敗記録を照合", createdAt: now,
                    attempts: attempts.prefix(6).map { .init(date: $0, reason: String(raw.prefix(500))) },
                    assessments: [
                        .init(reviewer: "時系列照合（Swift）", conclusion: "同じ作業と同じ失敗理由を別の時刻に確認。",
                              evidence: "作業ID \(row.id.uuidString) ／ \(attempts.count)回"),
                        .init(reviewer: "証拠照合（Swift）", conclusion: references == 0 ? "実際の原因を特定する資料を確認できない。" : "検証資料はあるが、時系列の一致だけでは原因を特定できない。",
                              evidence: "台帳の検証・ファイル記録\(references)件"),
                        .init(reviewer: "状態照合（Swift）", conclusion: recovery ? "台帳上では復旧している。完了済み作業は再実行しない。" : "同じ手順の繰り返しは保留し、条件の差を確認する余地がある。",
                              evidence: "現在の状態 \(row.status.rawValue) ／ 承認 \(row.approval.rawValue)")
                    ],
                    disagreement: "時系列は失敗の反復を示す。証拠照合では根本原因までは確定できない。",
                    recommendation: recovery ?
                        "保存した復旧結果を先に確認し、失敗時との差だけを記録する。" :
                        "同じ操作の再試行を保留し、失敗時の条件を一つ変えた安全な比較か、既存の別手段を選ぶ。",
                    externalNeeded: false, key: key))
                break
            }
        }
        return reports
    }

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "ja_JP"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
