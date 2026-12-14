import Foundation

@main
struct EvolutionCapabilitySmoke {
    struct CheckFailed: Error {
        let reason: String
    }

    @MainActor
    static func main() throws {
        let directory = try makeScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = EvolutionGate(folder: directory)
        let registry = EvolutionCapabilities(folder: directory)
        try gate.load()
        try registry.load()

        let researchID = UUID()
        let id = try registry.proposeSpectrum(researchID: researchID)
        let existing = try registry.proposeSpectrum(researchID: researchID)
        try check(existing == id, "duplicate proposal")
        let series = [2.0, 0, -2, 0, 2, 0, -2, 0]
        do {
            _ = try registry.runSpectrum(id, samples: series, task: UUID().uuidString)
            throw CheckFailed(reason: "execution before activation")
        } catch EvolutionCapabilityError.invalidState {}

        let proposal = try registry.verify(id)
        try check(proposal.stage == .awaitingApproval && proposal.verification?.checks.count == 6
                  && proposal.verification?.passed == true, "independent verification did not reach approval")
        let reloaded = EvolutionCapabilities(folder: directory)
        try reloaded.load()
        try check(reloaded.proposal(id)?.approvalBody == proposal.approvalBody, "manifest changed on restart")

        let activation = operation(proposal)
        let ticket = try gate.request(activation, requestedBy: "YURA", purpose: "試験対象の登録", permissions: proposal.requirements)
        do {
            _ = try gate.claimFixture(ticket, exact: activation, origin: .agentMessage)
            throw CheckFailed(reason: "agent message used as authorization")
        } catch EvolutionGateError.untrusted {}
        let changed = EvolutionOperation(kind: .activateCapability, target: id.uuidString, body: activation.body + "\n")
        do {
            _ = try gate.claimFixture(ticket, exact: changed, origin: .localOwnerUI)
            throw CheckFailed(reason: "changed manifest used as authorization")
        } catch EvolutionGateError.changed {}
        let receipt = try gate.claimFixture(ticket, exact: activation, origin: .localOwnerUI)
        try reloaded.activate(id, receipt: receipt)
        try gate.result(receipt, applied: true)

        let first = try reloaded.runSpectrum(id, samples: series, task: UUID().uuidString)
        let reused = try reloaded.runSpectrum(id, samples: [-1, 1, -1, 1, -1, 1, -1, 1], task: UUID().uuidString)
        try check(first.dominantBins == [2] && reused.dominantBins == [4] && reloaded.state.usages.count == 2,
                  "activation or reuse returned incorrect periods")
        try check(Set(reloaded.state.usages.map(\.sourceSHA256)).count == 2, "distinct inputs share a fingerprint")

        try reloaded.deactivate(id)
        do {
            _ = try reloaded.runSpectrum(id, samples: series, task: "test-disabled")
            throw CheckFailed(reason: "disabled capability ran")
        } catch EvolutionCapabilityError.invalidState {}
        try reloaded.restore(id)
        let restored = try require(reloaded.proposal(id))
        try check(restored.approvalBody != proposal.approvalBody, "restore reused an old fingerprint")
        do {
            try reloaded.activate(id, receipt: receipt)
            throw CheckFailed(reason: "old authorization activated a restored capability")
        } catch EvolutionCapabilityError.invalidApproval {}

        let restoreTicket = try gate.request(operation(restored), requestedBy: "YURA", purpose: "保存版の復元", permissions: [])
        let newReceipt = try gate.claimFixture(restoreTicket, exact: operation(restored), origin: .localOwnerUI)
        try reloaded.activate(id, receipt: newReceipt)
        let restartedAgain = EvolutionCapabilities(folder: directory)
        try restartedAgain.load()
        try check(restartedAgain.proposal(id)?.approvalID == restoreTicket && restartedAgain.state.usages.count == 2,
                  "recording failed across restart")

        print("PASS independent analytic spectrum verification (6 checks), bounded finite input, exact owner-approved activation and two distinct uses")
        print("PASS forged agent receipt, changed manifest, disabled execution, stale restoration receipt denied; reapproval and restart preserve history")
    }

    private static func operation(_ proposal: EvolutionCapabilityProposal) -> EvolutionOperation {
        .init(kind: .activateCapability, target: proposal.id.uuidString, body: proposal.approvalBody)
    }

    private static func require<T>(_ value: T?) throws -> T {
        guard let value else { throw CheckFailed(reason: "expected value unavailable") }
        return value
    }

    private static func check(_ valid: Bool, _ reason: String) throws {
        guard valid else { throw CheckFailed(reason: reason) }
    }

    private static func makeScratch() throws -> URL {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("YURA-Capability-Smoke-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return scratch
    }
}
