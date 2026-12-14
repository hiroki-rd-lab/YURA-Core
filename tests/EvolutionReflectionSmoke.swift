import Foundation

@main
struct EvolutionReflectionSmoke {
    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { throw EvolutionLearningError.invalid }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let calendar = testCalendar()
        let start = try date("2026-12-12T09:00:00+09:00")
        let noon = try date("2026-12-12T12:00:00+09:00")
        let nextMorning = try date("2026-12-13T08:00:00+09:00")
        let nextEvening = try date("2026-12-13T18:00:00+09:00")
        let learning = EvolutionLearning(folder: root)
        try learning.load()

        let text = "率直な感想は「操作の仕方もこれの何が興味深いかわからない」。"
        let research = UUID()
        let asset = UUID()
        let feedback = try learning.recordFeedback(text: text, target: "拡散方程式の視覚化実験", researchID: research,
                                                   scope: "project", assetID: asset, now: start)
        try require(learning.state.feedback.first?.text == text && learning.state.feedback.first?.assetID == asset,
                    "Original feedback, research and asset links preserved")
        let skill = try learning.proposeSkill(feedbackID: feedback, now: start)
        try require(learning.state.skills.first?.kind == .interactiveReview, "Feedback chooses an interaction review candidate")
        let comparison = try learning.verifySkill(skill, now: start)
        try require(comparison.fixture && comparison.baseline.checks.isEmpty && comparison.revised.checks.count == 4 && comparison.passed,
                    "The fixed input tests the checker and does not claim a real visual assessment")
        try learning.markSkillApprovalPending(skill, now: start)
        try require(learning.applicableSkills(kind: "interactiveReview", researchID: research).isEmpty,
                    "Pending approval grants no ability")

        #if YURA_EVOLUTION_SMOKE
        let gate = EvolutionGate(folder: root)
        try gate.load()
        let operation = EvolutionOperation(kind: .enableSkill, target: skill.uuidString, body: try learning.approvalBody(skill))
        let ticket = try gate.request(operation, requestedBy: "fixture", purpose: "静的チェックの範囲を確認", permissions: [])
        let receipt = try gate.claimFixture(ticket, exact: operation, origin: .localOwnerUI)
        try learning.enableSkill(skill, receipt: receipt, now: start)
        try gate.result(receipt, applied: true)
        let sample = EvolutionMarkupEvidence(title: "別の資料の静的確認", reference: "fixture:reuse",
                                             html: "<canvas aria-label='格子'></canvas><output>基準と対照</output><button>Reset</button>")
        let work = UUID()
        _ = try learning.inspectWithSkill(skill, taskID: work, researchID: research, sample: sample, now: start)
        _ = try learning.inspectWithSkill(skill, taskID: work, researchID: research, sample: sample, now: start)
        try require(learning.state.skills.first?.uses.count == 1, "Same work and file are not recorded twice")
        try require(learning.applicableSkills(kind: "interactiveReview", researchID: UUID()).isEmpty,
                    "Project-approved skill does not leak into other projects")
        try learning.disableSkill(skill, now: start)
        try require(learning.applicableSkills(kind: "interactiveReview", researchID: research).isEmpty,
                    "Disable withdraws use while keeping the evidence")
        do {
            _ = try learning.inspectWithSkill(skill, taskID: work, researchID: research, sample: sample, now: start)
            throw Failure(text: "A disabled skill must not be invoked even for an older task")
        } catch EvolutionLearningError.invalid {}
        #endif
        print("PASS original user note, scoped skill, static baseline/revision and approval boundary")

        try learning.configure(enabled: true, hour: 11, minute: 0, now: start, calendar: calendar)
        func unexpectedRows() -> [EvolutionTaskRow] { fatalError("Deferred or duplicate schedule must not read the task snapshot") }
        let early = try learning.runIfDue(now: start, canRun: true, rows: unexpectedRows(), calendar: calendar)
        try require(!early, "Schedule never runs before the configured time")
        let deferred = try learning.runIfDue(now: noon, canRun: false, rows: unexpectedRows(), calendar: calendar)
        try require(!deferred && learning.state.schedule.pendingSince != nil, "Busy machine persists a pending slot without doing work")

        let resumed = EvolutionLearning(folder: root)
        try resumed.load()
        let evidenceDate1 = noon.addingTimeInterval(-2 * 60)
        let evidenceDate2 = noon.addingTimeInterval(-60)
        let failedID = UUID()
        let repeated = EvolutionTaskRow(id: failedID, source: .collective, summary: "数式の照合", request: "対象の式を確認",
            requester: "YURA", assignee: "Engineer", status: .failed, createdAt: start, updatedAt: evidenceDate2,
            issue: "入力条件の欠落", attempts: 2, methodFingerprint: "validated-formula",
            history: [.init(status: .failed, date: evidenceDate1, note: "入力条件の欠落"),
                      .init(status: .failed, date: evidenceDate2, note: "入力条件の欠落")])
        let sameInstant = EvolutionTaskRow(source: .collective, summary: "同じイベントの重複", request: "確認",
            requester: "YURA", assignee: "Verifier", status: .failed, createdAt: start, updatedAt: evidenceDate2,
            history: [.init(status: .failed, date: evidenceDate2, note: "入力条件の欠落"),
                      .init(status: .failed, date: evidenceDate2, note: "入力条件の欠落")])
        let waiting = EvolutionTaskRow(source: .evolution, summary: "承認待ちの固定データ", request: "確認",
            requester: "YURA", assignee: "YURA", status: .awaitingApproval, createdAt: start, updatedAt: evidenceDate2)
        let overdue = EvolutionTaskRow(source: .evolution, summary: "期限を過ぎた固定データ", request: "確認",
            requester: "YURA", assignee: "YURA", status: .onHold, createdAt: start, updatedAt: evidenceDate2,
            dueAt: evidenceDate1)
        var callbackWasCalled = false
        let processed = try resumed.runIfDue(now: nextMorning, canRun: true, rows: [repeated, sameInstant, waiting, overdue],
                                             calendar: calendar) { callbackWasCalled = true }
        try require(processed && callbackWasCalled && resumed.state.schedule.pendingSince == nil &&
                    resumed.state.schedule.lastScheduledRunAt == nextMorning, "Restart restores the deferred slot and runs once")
        let first = resumed.state.reviews.last
        try require(first?.reviewedCount == 4 && first?.modelCalls == 0 &&
                    first?.findings.contains(where: { $0.kind == .approval }) == true &&
                    first?.findings.contains(where: { $0.kind == .overdue }) == true, "Scheduled review reports observed states")
        try require(resumed.state.councils.count == 1 && resumed.state.councils.first?.taskID == failedID &&
                    resumed.state.councils.first?.attempts.count == 2 && resumed.state.councils.first?.assessments.count == 3,
                    "Distinct repeated evidence generates one bounded independent Council")
        let extra = try resumed.runIfDue(now: nextEvening, canRun: true, rows: unexpectedRows(), calendar: calendar)
        try require(!extra, "Catch-up and the regular slot cannot both run on one local day")
        let noWork = try resumed.review(rows: [], now: nextEvening, calendar: calendar)
        try require(noWork.findings.isEmpty && noWork.councilIDs.isEmpty && noWork.reviewedCount == 0,
                    "Empty activity generates no fabricated proposal")
        try resumed.configure(enabled: false, hour: 11, minute: 0, now: nextEvening, calendar: calendar)
        let tomorrow = try date("2026-12-14T18:00:00+09:00")
        let stopped = try resumed.runIfDue(now: tomorrow, canRun: true, rows: unexpectedRows(), calendar: calendar)
        try require(!stopped && resumed.state.schedule.nextAt == nil && resumed.state.councils.count == 1,
                    "Explicit pause is preserved and Council did not loop")
        print("PASS scheduled deferral, restart, daily limit, no-evidence review, repeated failure Council and pause")
    }

    private static func testCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 9 * 3600) ?? .current
        return calendar
    }

    private static func date(_ text: String) throws -> Date {
        guard let value = ISO8601DateFormatter().date(from: text) else { throw EvolutionLearningError.invalid }
        return value
    }

    private static func require(_ condition: Bool, _ text: String) throws {
        guard condition else { throw Failure(text: text) }
    }

    private struct Failure: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }
}
