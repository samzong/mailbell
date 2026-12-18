import Foundation

/// Owns the single completion of an in-progress `NWConnection` connect attempt.
///
/// Network.framework can report readiness, failure, or cancellation, and a
/// `cancel()` issued before readiness (or even before `store` runs) may produce
/// no callback at all. Holding both the continuation and any early outcome
/// under one lock guarantees at-most-once resume and ensures a late `store()`
/// resolves immediately instead of hanging.
///
/// Adapted from martonpaulo/mailbell (MIT).
final class PendingConnectContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var completedResult: Result<Void, Error>?

    var isPending: Bool {
        lock.withLock {
            continuation != nil && completedResult == nil
        }
    }

    func store(_ continuation: CheckedContinuation<Void, Error>) {
        let earlyResult: Result<Void, Error>? = lock.withLock {
            if let existing = completedResult {
                return existing
            }
            self.continuation = continuation
            return nil
        }

        if let earlyResult {
            continuation.resume(with: earlyResult)
        }
    }

    @discardableResult
    func finish(throwing error: Error?) -> Bool {
        let result: Result<Void, Error> = error.map(Result.failure) ?? .success(())
        let pending: CheckedContinuation<Void, Error>? = lock.withLock {
            if completedResult != nil {
                return nil
            }
            completedResult = result
            let stored = continuation
            continuation = nil
            return stored
        }

        if let pending {
            pending.resume(with: result)
            return true
        }
        return false
    }
}
