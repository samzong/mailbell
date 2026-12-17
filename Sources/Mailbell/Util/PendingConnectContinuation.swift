import Foundation

/// Owns the single completion of an in-progress `NWConnection` connect attempt.
///
/// Network.framework can report readiness, failure, or cancellation, and a
/// `cancel()` issued before readiness may produce no callback at all. Holding
/// the continuation under a lock lets cancellation and timeouts finish the
/// attempt deterministically while guaranteeing at-most-once resume.
///
/// Adapted from martonpaulo/mailbell (MIT).
final class PendingConnectContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?

    var isPending: Bool {
        lock.lock()
        defer { lock.unlock() }
        return continuation != nil
    }

    func store(_ continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        defer { lock.unlock() }
        self.continuation = continuation
    }

    @discardableResult
    func finish(throwing error: Error?) -> Bool {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()

        guard let continuation else { return false }
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
        return true
    }
}
