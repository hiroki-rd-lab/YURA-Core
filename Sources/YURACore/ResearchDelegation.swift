import Foundation

struct ResearchModelApproval: Encodable {
    let id: UUID
    let model: String
    let request: String
    let expiresAt: Date
}

@MainActor
final class ResearchDelegation {
    enum Failure: LocalizedError {
        case busy, invalid, expired, rejected

        var errorDescription: String? {
            switch self {
            case .busy: "すでにCodexへの送信が承認待ちです。"
            case .invalid: "承認した送信内容を確認できません。"
            case .expired: "Codexへの送信承認の有効期限が切れました。"
            case .rejected: "Codexへの送信が見送られたため、研究を保留しました。"
            }
        }
    }

    @MainActor
    final class Permit {
        fileprivate let issuer: UUID
        fileprivate let target: EngineTarget
        fileprivate let approval: ResearchModelApproval
        fileprivate var used = false

        fileprivate init(issuer: UUID, target: EngineTarget, approval: ResearchModelApproval) {
            self.issuer = issuer
            self.target = target
            self.approval = approval
        }
    }

    private struct Waiting {
        let target: EngineTarget
        let approval: ResearchModelApproval
        let continuation: CheckedContinuation<Permit, any Error>
        let onChange: @MainActor () -> Void
    }

    private let issuer = UUID()
    private let duration: Int
    private var waiting: Waiting?
    private var expiryTask: Task<Void, Never>?

    var pending: ResearchModelApproval? { waiting?.approval }

    init(duration: Int = 600) {
        self.duration = max(1, duration)
    }

    func wait(for target: EngineTarget, prompt: String, onChange: @escaping @MainActor () -> Void) async throws -> Permit {
        try Task.checkCancellation()
        guard target.engine == .codex, !prompt.isEmpty, prompt.utf8.count <= 32_000 else { throw Failure.invalid }
        guard waiting == nil else { throw Failure.busy }
        let approval = ResearchModelApproval(id: UUID(), model: target.model, request: prompt,
                                             expiresAt: Date().addingTimeInterval(TimeInterval(duration)))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiting = Waiting(target: target, approval: approval, continuation: continuation, onChange: onChange)
                expiryTask = Task { [weak self, duration] in
                    do { try await Task.sleep(for: .seconds(duration)) } catch { return }
                    self?.fail(approval.id, with: Failure.expired)
                }
                onChange()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.fail(approval.id, with: CancellationError()) }
        }
    }

    func resolve(_ id: UUID, confirmed: Bool) {
        guard let waiting, waiting.approval.id == id else { return }
        let result: Result<Permit, any Error>
        if waiting.approval.expiresAt <= Date() {
            result = .failure(Failure.expired)
        } else if confirmed {
            result = .success(Permit(issuer: issuer, target: waiting.target, approval: waiting.approval))
        } else {
            result = .failure(Failure.rejected)
        }
        finish(waiting, with: result)
    }

    func cancel() {
        if let id = pending?.id { fail(id, with: CancellationError()) }
    }

    func run(_ permit: Permit, router: EngineRouter, timeout: Duration = .seconds(105)) async throws -> String {
        guard permit.issuer == issuer, permit.target.engine == .codex, !permit.used else { throw Failure.invalid }
        permit.used = true
        guard permit.approval.expiresAt > Date() else { throw Failure.expired }
        try Task.checkCancellation()
        return try await router.run(permit.target, prompt: permit.approval.request, timeout: timeout) { _ in }
    }

    private func fail(_ id: UUID, with error: any Error) {
        guard let waiting, waiting.approval.id == id else { return }
        finish(waiting, with: .failure(error))
    }

    private func finish(_ waiting: Waiting, with result: Result<Permit, any Error>) {
        self.waiting = nil
        expiryTask?.cancel()
        expiryTask = nil
        waiting.continuation.resume(with: result)
        waiting.onChange()
    }
}
