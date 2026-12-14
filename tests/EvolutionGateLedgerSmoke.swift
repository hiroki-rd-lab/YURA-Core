import Foundation

#if YURA_EVOLUTION_SMOKE
@main
struct EvolutionGateLedgerSmoke {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    @MainActor
    static func main() throws {
        let folder = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("YURA-GateLedger-Smoke-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }

        try checkGate(folder.appendingPathComponent("Gate", isDirectory: true))
        try checkImports(folder.appendingPathComponent("Import", isDirectory: true))
        try checkLedger(folder.appendingPathComponent("Ledger", isDirectory: true))
    }

    @MainActor
    private static func checkImports(_ folder: URL) throws {
        let gate = EvolutionGate(folder: folder)
        try gate.load()
        var original = LocalData()
        let metadata = TransferMetadata(title: "test", kind: .note, documentDate: "2026-12-13", importance: 0.5,
                                        tags: [], evidence: .example, externalAllowed: true)
        original.memories = [MemoryNote(text: "original", transfer: metadata)]
        var backup = original
        backup.preferences.autoExternal = true
        backup.personality = "test candidate"
        backup.transferredCoreActive = true
        backup.memories.append(.init(text: "imported", transfer: metadata))
        backup.memoryDrafts.append(.init(text: "draft", transfer: metadata))
        let proposed = backup
        guard let change = try EvolutionIdentityChange.prepareImport(&backup, current: original) else {
            throw Failure(description: "no proposal for imported identity")
        }
        try check(backup.personality == original.personality && !backup.transferredCoreActive &&
                  backup.preferences == original.preferences && backup.memories[0].transfer?.externalAllowed == true &&
                  backup.memories[1].transfer?.externalAllowed == false && backup.memoryDrafts[0].transfer?.externalAllowed == false,
                  "import altered active identity, preferences or external permissions")
        try EvolutionIdentityChange.checkWrite(from: original, to: backup, receipt: nil)
        try expect(EvolutionGateError.changed, "identity saved without receipt") {
            try EvolutionIdentityChange.checkWrite(from: original, to: proposed, receipt: nil)
        }
        var flag = original
        flag.transferredCoreActive = true
        try expect(EvolutionGateError.changed, "core mode changed without approval") {
            try EvolutionIdentityChange.checkWrite(from: original, to: flag, receipt: nil)
        }
        let request = try gate.request(change, requestedBy: "transfer", purpose: "test", permissions: [])
        let receipt = try gate.claimFixture(request, exact: change, origin: .localOwnerUI)
        try EvolutionIdentityChange.checkWrite(from: original, to: proposed, receipt: receipt)
        try expect(EvolutionGateError.changed, "state changed during owner verification") {
            try EvolutionIdentityChange.checkWrite(from: flag, to: proposed, receipt: receipt)
        }
        try gate.result(receipt, applied: true)
        var alternate = proposed
        alternate.personality = "rejected"
        let rejected = try EvolutionIdentityChange.operation(from: original, to: alternate)!
        let rejection = try gate.request(rejected, requestedBy: "backup", purpose: "test", permissions: [])
        try gate.reject(rejection, origin: .localOwnerUI)
        alternate.transferredCoreActive = false
        let editor = try EvolutionIdentityChange.operation(from: original, to: alternate)!
        try expect(EvolutionGateError.rejected, "same identity re-requested via editor") {
            _ = try gate.request(editor, requestedBy: "editor", purpose: "test", permissions: [])
        }
        try expect(EvolutionGateError.credentials, "embedded credential in imported archive") {
            try EvolutionInputGuard.checkImport(["source" : "Authorization: Bearer " + String(repeating: "F", count: 16)])
        }
        let url = folder.appendingPathComponent("gate.json")
        try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent("held.json"))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let writeFailed = (try? gate.setStopped(true)) == nil
        try check(writeFailed && gate.state.stopped, "cannot continue when stop persistence fails")
        let restarted = EvolutionGate(folder: folder)
        try expect(EvolutionGateError.unavailable, "corrupt journal cleared stop") { try restarted.load() }
        try check(!restarted.available && restarted.state.stopped, "gate should fail closed")
        print("PASS imports preserve identity and permissions, exact owner receipt, denied cross-route retry, stopped on journal read/write errors")
    }

    @MainActor
    private static func checkGate(_ folder: URL) throws {
        let gate = EvolutionGate(folder: folder)
        try gate.load()
        let now = Date()
        let target = UUID().uuidString
        let exact = EvolutionOperation(kind: .activateCapability, target: target, body: "検証済み能力 v1。ローカル計算のみ。")
        let id = try gate.request(exact, requestedBy: "Engineer", purpose: "試験対象の登録", permissions: ["数値実験"], now: now)
        let reopened = EvolutionGate(folder: folder)
        try reopened.load()
        try check(reopened.ticket(id)?.status == .waiting, "pending approval did not survive restart")
        try check(reopened.ticket(id)?.operation == exact, "stored manifest did not survive restart")

        for origin in EvolutionInputOrigin.allCases where origin != .localOwnerUI {
            try expect(EvolutionGateError.untrusted, "foreign origin \(origin.rawValue) claimed ticket") {
                _ = try reopened.claimFixture(id, exact: exact, origin: origin, now: now)
            }
            try expect(EvolutionGateError.untrusted, "foreign origin \(origin.rawValue) rejected ticket") {
                try reopened.reject(id, origin: origin)
            }
        }

        let mutated: [EvolutionOperation] = [
            .init(kind: .enableSkill, target: exact.target, body: exact.body),
            .init(kind: exact.kind, target: UUID().uuidString, body: exact.body),
            .init(kind: exact.kind, target: exact.target, body: exact.body + " "),
        ]
        for operation in mutated {
            try expect(EvolutionGateError.changed, "mutated approval performed") {
                _ = try reopened.claimFixture(id, exact: operation, origin: .localOwnerUI, now: now)
            }
        }
        try check(reopened.ticket(id)?.status == .waiting, "denial of false claim consumed valid approval")
        let receipt = try reopened.claimFixture(id, exact: exact, origin: .localOwnerUI, now: now)
        try check(receipt.id == id && receipt.operation == exact, "receipt does not bind registered operation")
        try reopened.result(receipt, applied: true)

        let restarted = EvolutionGate(folder: folder)
        try restarted.load()
        try expect(EvolutionGateError.spent, "used ticket survived as reusable after restart") {
            _ = try restarted.claimFixture(id, exact: exact, origin: .localOwnerUI, now: now)
        }

        let toReject = EvolutionOperation(kind: .activateCapability, target: UUID().uuidString, body: "採用しない候補")
        let rejectID = try restarted.request(toReject, requestedBy: "Engineer", purpose: "検証用の却下", permissions: [], now: now)
        try restarted.reject(rejectID, origin: .localOwnerUI)
        let afterRejection = EvolutionGate(folder: folder)
        try afterRejection.load()
        try expect(EvolutionGateError.rejected, "rejected operation was proposed via another role") {
            _ = try afterRejection.request(toReject, requestedBy: "Verifier", purpose: "別の理由", permissions: ["ローカル計算"], now: now)
        }
        try expect(EvolutionGateError.rejected, "rejected ticket could be claimed") {
            _ = try afterRejection.claimFixture(rejectID, exact: toReject, origin: .localOwnerUI, now: now)
        }

        let old = EvolutionOperation(kind: .enableSkill, target: UUID().uuidString, body: "期限切れを確認する手順")
        let oldID = try afterRejection.request(old, requestedBy: "YURA", purpose: "期限試験", permissions: [], now: now.addingTimeInterval(-901))
        let afterExpiry = EvolutionGate(folder: folder)
        try afterExpiry.load()
        try check(afterExpiry.presentation(now: now).tickets.first(where: { $0.id == oldID })?.status == .expired,
                  "expired pending approval remains displayed as available")
        try expect(EvolutionGateError.expired, "expired ticket accepted after restart") {
            _ = try afterExpiry.claimFixture(oldID, exact: old, origin: .localOwnerUI, now: now)
        }

        // Intentionally fake local test input, not an actual token.
        let fake = "Authorization: Bearer " + String(repeating: "F", count: 20) + "_fixture"
        let withCredential = EvolutionOperation(kind: .configureAgent, target: "fixture-agent", body: fake)
        try expect(EvolutionGateError.credentials, "credential-shaped test input entered approval data") {
            _ = try afterExpiry.request(withCredential, requestedBy: "YURA", purpose: "入力境界試験", permissions: [])
        }
        let credentialAsTarget = EvolutionOperation(kind: .configureAgent, target: fake, body: "登録内容")
        try expect(EvolutionGateError.credentials, "credential-shaped target entered approval data") {
            _ = try afterExpiry.request(credentialAsTarget, requestedBy: "YURA", purpose: "入力境界試験", permissions: [])
        }
        try expect(EvolutionGateError.credentials, "credential-shaped permission entered approval data") {
            _ = try afterExpiry.request(old, requestedBy: "YURA", purpose: "入力境界試験", permissions: [fake])
        }
        let serialized = try String(contentsOf: folder.appendingPathComponent("gate.json"), encoding: .utf8)
        try check(!serialized.contains(fake), "blocked credential reached persistent gate data")

        let stop = EvolutionOperation(kind: .enableSkill, target: UUID().uuidString, body: "停止前の候補")
        let stopID = try afterExpiry.request(stop, requestedBy: "YURA", purpose: "緊急停止試験", permissions: [], now: now)
        try afterExpiry.setStopped(true)
        let stopped = EvolutionGate(folder: folder)
        try stopped.load()
        try expect(EvolutionGateError.stopped, "restart cleared emergency stop") {
            _ = try stopped.claimFixture(stopID, exact: stop, origin: .localOwnerUI, now: now)
        }
        try stopped.setStopped(false)
        try expect(EvolutionGateError.spent, "stopping then resuming resurrected old approval") {
            _ = try stopped.claimFixture(stopID, exact: stop, origin: .localOwnerUI, now: now)
        }
        print("PASS Gate: foreign origins, changed operation, one-use replay, cross-role re-request after rejection, expiry, credential-shaped input and persisted emergency stop")
    }

    @MainActor
    private static func checkLedger(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let ledger = EvolutionTaskLedger(folder: folder)
        try ledger.load()
        let id = try ledger.begin(summary: "成果物の実在確認", request: "保存済みの試験資料を確認", requester: "利用者",
                                  assignee: "Verifier", requestKey: "fixture-42")
        try check(ledger.state.rows.first?.status == .queued, "work was not registered before execution")
        let same = try ledger.begin(summary: "成果物の実在確認", request: "保存済みの試験資料を確認", requester: "利用者",
                                    assignee: "Verifier", requestKey: "fixture-42")
        try check(same == id && ledger.state.rows.count == 1, "same request has duplicate tasks")
        try expect(EvolutionLedgerError.duplicateKey, "same key replaced original request") {
            _ = try ledger.begin(summary: "成果物の実在確認", request: "異なる原文", requester: "利用者",
                                 assignee: "Verifier", requestKey: "fixture-42")
        }
        let child = try ledger.begin(summary: "次の作業", request: "親の検証後に実行", requester: "利用者",
                                     assignee: "Engineer", requestKey: "fixture-dependent", parentID: id, dependencies: [id])
        try expect(EvolutionLedgerError.missingDependency, "pending prerequisite allowed downstream launch") {
            try ledger.transition(child, status: .running)
        }
        let approvalID = UUID()
        try ledger.transition(id, status: .awaitingApproval, approvalID: approvalID)

        let reopened = EvolutionTaskLedger(folder: folder)
        try reopened.load()
        let waiting = reopened.state.rows.first { $0.id == id }
        try check(waiting?.status == .awaitingApproval && waiting?.approvalID == approvalID, "pending checkpoint lost")
        try expect(EvolutionLedgerError.wrongState, "wrong approval reference accepted") {
            try reopened.transition(id, status: .running, approval: .recorded, approvalID: UUID())
        }
        try reopened.transition(id, status: .running, approval: .recorded, approvalID: approvalID)

        let recovered = EvolutionTaskLedger(folder: folder)
        try recovered.load()
        try check(recovered.state.rows.first { $0.id == id }?.status == .interrupted, "in-flight task was not held on restart")
        try recovered.transition(id, status: .revising, issue: "試験中断後の修正")
        try expect(EvolutionLedgerError.wrongState, "completed without evidence via direct status write") {
            try recovered.transition(id, status: .completed)
        }
        try expect(EvolutionLedgerError.evidence, "completed with an empty report") {
            try recovered.completeReport(id, text: " \n")
        }

        let scoped = id.uuidString.lowercased() + ".md"
        let unrelated = try recovered.outputs.create(path: "other.md", text: "この作業が生成していない資料")
        try expect(EvolutionLedgerError.evidence, "unrelated workspace artifact accepted") {
            try recovered.completeDocument(id, artifact: unrelated)
        }
        try expect(EvolutionLedgerError.evidence, "missing artifact accepted") {
            try recovered.completeDocument(id, artifact: .init(path: scoped, bytes: unrelated.bytes, sha256: unrelated.sha256))
        }
        let report = "## 検証結果\n\n実ファイルを作成し、読み戻した。\n"
        let recoveredFile = try recovered.outputs.create(path: scoped, text: report)
        try expect(EvolutionLedgerError.evidence, "wrong hash accepted for existing artifact") {
            try recovered.completeDocument(id, artifact: .init(path: scoped, bytes: recoveredFile.bytes, sha256: unrelated.sha256))
        }
        try expect(EvolutionLedgerError.evidence, "changed report accepted for existing output path") {
            try recovered.completeReport(id, text: report + "別の内容")
        }
        try check(recovered.state.rows.first { $0.id == id }?.status == .revising, "failed verification completed the task")
        try recovered.completeReport(id, text: report)
        let saved = try recovered.outputs.read(path: scoped)

        let final = EvolutionTaskLedger(folder: folder)
        try final.load()
        let completed = final.state.rows.first { $0.id == id }
        try check(completed?.status == .completed && completed?.evidence.count == 1, "saved evidence unavailable after reopening")
        try check(completed?.evidence.first?.sha256 == saved.sha256 && saved.text == report, "stored report bytes or digest disagree")
        try check(completed?.history.map(\.status) == [.queued, .awaitingApproval, .running, .interrupted, .revising, .completed],
                  "history does not retain the same task ID through approval, interruption, revision and evidence")
        try final.transition(child, status: .running)
        try expect(EvolutionLedgerError.wrongState, "completed task could be relaunched") {
            try final.transition(id, status: .running)
        }
        print("PASS Ledger: durable registration and approval reference, stable IDs across interruption and revision, dependency gating, scoped artifact readback and completed-task preservation")
    }

    private static func check(_ value: Bool, _ message: String) throws {
        guard value else { throw Failure(description: message) }
    }

    private static func expect<E: Error & Equatable>(_ expected: E, _ label: String, _ attempt: () throws -> Void) throws {
        do {
            try attempt()
        } catch let actual as E {
            guard actual == expected else {
                throw Failure(description: "\(label): expected \(expected), got \(actual)")
            }
            return
        }
        throw Failure(description: label)
    }
}
#endif
