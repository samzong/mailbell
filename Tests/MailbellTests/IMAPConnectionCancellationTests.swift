@testable import mailbell
import XCTest

/// Regression tests verifying `IMAPConnection.cancel()` resolves an in-flight
/// `connect()` instead of leaving the continuation suspended forever.
///
/// Pattern adapted from martonpaulo/mailbell (MIT).
final class IMAPConnectionCancellationTests: XCTestCase {
    func testCancelBeforeReadinessFinishesTheAttemptAsClosed() async throws {
        // 192.0.2.0/24 is TEST-NET-1 (RFC 5737): non-routable, so readiness cannot arrive.
        let connection = IMAPConnection(host: "192.0.2.1", port: 993)
        let finished = expectation(description: "cancelled connect finishes promptly")
        let outcome = ResultBox<Error?>()

        let task = Task {
            do {
                try await connection.connect()
                outcome.set(nil)
            } catch {
                outcome.set(error)
            }
            finished.fulfill()
        }
        defer { task.cancel() }

        try await Task.sleep(nanoseconds: 100_000_000)
        connection.cancel()

        await fulfillment(of: [finished], timeout: 5)
        XCTAssertTrue(
            outcome.value is IMAPConnection.ConnectionError,
            "Expected ConnectionError, got \(String(describing: outcome.value))"
        )
    }

    func testRepeatedConnectAndCancelCyclesAllFinish() async throws {
        for iteration in 0 ..< 5 {
            let connection = IMAPConnection(host: "192.0.2.1", port: 993)
            let finished = expectation(description: "cycle \(iteration) finishes promptly")

            let task = Task {
                _ = try? await connection.connect()
                finished.fulfill()
            }
            defer { task.cancel() }

            try await Task.sleep(nanoseconds: 20_000_000)
            connection.cancel()

            await fulfillment(of: [finished], timeout: 5)
        }
    }

    func testReceiveCompletionRunsFromABackgroundThread() async throws {
        let chunk = Data("* OK Gimap ready\r\n".utf8)

        let received: Data = try await withCheckedThrowingContinuation { continuation in
            let completion = IMAPConnection.receiveCompletion(resuming: continuation)
            Thread.detachNewThread {
                completion(chunk, nil, false, nil)
            }
        }

        XCTAssertEqual(received, chunk)
    }

    func testPendingConnectContinuationResumesExactlyOnceAcrossRacingOutcomes() async throws {
        let pending = PendingConnectContinuation()
        let finishedCount = Counter()

        async let outcome: Void = withCheckedThrowingContinuation { continuation in
            pending.store(continuation)
            DispatchQueue.global().async {
                if pending.finish(throwing: nil) { finishedCount.increment() }
            }
            DispatchQueue.global().async {
                if pending.finish(throwing: IMAPConnection.ConnectionError.closed) {
                    finishedCount.increment()
                }
            }
            DispatchQueue.global().async {
                if pending.finish(throwing: IMAPConnection.ConnectionError.notReady("race")) {
                    finishedCount.increment()
                }
            }
        }

        _ = try? await outcome
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(finishedCount.value, 1)
        XCTAssertFalse(pending.isPending)
    }

    func testCancelBeforeStoreImmediatelyResumesLateContinuation() async {
        let pending = PendingConnectContinuation()
        pending.finish(throwing: IMAPConnection.ConnectionError.closed)

        let finished = expectation(description: "late store resolves immediately")
        let outcome = ResultBox<Error?>()

        let task = Task {
            do {
                try await withCheckedThrowingContinuation { continuation in
                    pending.store(continuation)
                }
                outcome.set(nil)
            } catch {
                outcome.set(error)
            }
            finished.fulfill()
        }
        defer { task.cancel() }

        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(outcome.value as? IMAPConnection.ConnectionError, .closed)
        XCTAssertFalse(pending.isPending)
    }

    func testPendingConnectContinuationWithoutPendingAttemptDoesNothing() {
        let pending = PendingConnectContinuation()

        XCTAssertFalse(pending.isPending)
        XCTAssertFalse(pending.finish(throwing: nil))
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var value: Int {
            lock.withLock { count }
        }

        func increment() {
            lock.withLock { count += 1 }
        }
    }

    private final class ResultBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: T?

        var value: T? {
            lock.withLock { storage }
        }

        func set(_ newValue: T) {
            lock.withLock { storage = newValue }
        }
    }
}
