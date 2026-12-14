import Foundation

@MainActor
final class ResearchTestCodex: EngineAdapter {
    let id = EngineID.codex
    private(set) var sent: [(model: String, prompt: String)] = []

    func models() async throws -> [EngineModel] { [.init(id: "test-model", title: "Test model")] }

    func run(prompt: String, model: String, onUpdate: @escaping (EngineUpdate) -> Void) async throws -> String {
        sent.append((model, prompt))
        return "fixture response"
    }

    func cancel() {}
}

@main
@MainActor
enum ResearchDelegationSmoke {
    enum Failure: Error { case notPending, sentWithoutApproval, duplicateSend, wrongBody }

    static func main() async throws {
        let engine = ResearchTestCodex()
        let router = EngineRouter([engine])
        let controller = ResearchDelegation(duration: 1)
        let target = EngineTarget(engine: .codex, model: "test-model")
        let body = "公開可能な合成質問。\n検索やファイル操作は不要。"
        do {
            _ = try await router.run(target, prompt: "api_key=" + String(repeating: "Z", count: 18)) { _ in }
            throw Failure.sentWithoutApproval
        } catch EvolutionGateError.credentials {}
        guard engine.sent.isEmpty else { throw Failure.sentWithoutApproval }
        print("PASS credential-shaped fixture did not reach the engine adapter")

        func prepare() -> Task<ResearchDelegation.Permit, any Error> {
            Task { try await controller.wait(for: target, prompt: body, onChange: {}) }
        }

        func pending() async throws -> ResearchModelApproval {
            for _ in 0..<30 {
                if let approval = controller.pending { return approval }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw Failure.notPending
        }

        let rejected = prepare()
        let proposal = try await pending()
        controller.resolve(UUID(), confirmed: true)
        guard controller.pending?.id == proposal.id, engine.sent.isEmpty else { throw Failure.sentWithoutApproval }
        controller.resolve(proposal.id, confirmed: false)
        do { _ = try await rejected.value; throw Failure.sentWithoutApproval }
        catch ResearchDelegation.Failure.rejected {}

        let cancelled = prepare()
        let cancelledID = try await pending().id
        cancelled.cancel()
        do { _ = try await cancelled.value; throw Failure.sentWithoutApproval }
        catch is CancellationError {}
        controller.resolve(cancelledID, confirmed: true)

        let expired = prepare()
        _ = try await pending()
        do { _ = try await expired.value; throw Failure.sentWithoutApproval }
        catch ResearchDelegation.Failure.expired {}
        guard engine.sent.isEmpty else { throw Failure.sentWithoutApproval }

        let approved = prepare()
        let approval = try await pending()
        controller.resolve(approval.id, confirmed: true)
        let permit = try await approved.value
        _ = try await controller.run(permit, router: router)
        controller.resolve(approval.id, confirmed: true)
        do { _ = try await controller.run(permit, router: router); throw Failure.duplicateSend }
        catch ResearchDelegation.Failure.invalid {}
        guard engine.sent.count == 1, engine.sent.first?.model == approval.model,
              engine.sent.first?.prompt == approval.request, approval.request == body else { throw Failure.wrongBody }
        print("PASS research Codex approval exact preview, wrong ID, rejection, cancellation, expiration and single use")
    }
}
