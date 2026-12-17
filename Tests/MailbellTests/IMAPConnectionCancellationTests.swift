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
        let connected = Task { try await connection.connect() }

        try await Task.sleep(nanoseconds: 100_000_000)
        connection.cancel()

        do {
            _ = try await withTimeout(seconds: 5) { try await connected.value }
            XCTFail("Expected cancelled connect to fail")
        } catch is IMAPConnection.ConnectionError {
            // Expected cancellation outcome.
        } catch is TimeoutError {
            XCTFail("connect() stayed suspended after cancel()")
        }
    }

    func testRepeatedConnectAndCancelCyclesAllFinish() async throws {
        for _ in 0..<5 {
            let connection = IMAPConnection(host: "192.0.2.1", port: 993)
            let connected = Task { try await connection.connect() }
            try await Task.sleep(nanoseconds: 20_000_000)
            connection.cancel()

            do {
                _ = try await withTimeout(seconds: 5) { try await connected.value }
            } catch is TimeoutError {
                return XCTFail("Cancelled connect leaked as a suspended task")
            } catch {
                // Any thrown error confirms the attempt finished.
            }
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
                if pending.finish(throwing: IMAPConnection.ConnectionError.closed) { finishedCount.increment() }
            }
            DispatchQueue.global().async {
                if pending.finish(throwing: IMAPConnection.ConnectionError.notReady("race")) { finishedCount.increment() }
            }
        }

        _ = try? await outcome
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(finishedCount.value, 1)
        XCTAssertFalse(pending.isPending)
    }

    func testPendingConnectContinuationWithoutPendingAttemptDoesNothing() {
        let pending = PendingConnectContinuation()

        XCTAssertFalse(pending.isPending)
        XCTAssertFalse(pending.finish(throwing: nil))
    }

    private struct TimeoutError: Error {}

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }

        func increment() {
            lock.lock()
            count += 1
            lock.unlock()
        }
    }

    private func withTimeout<T: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TimeoutError()
            }
            guard let result = try await group.next() else { throw TimeoutError() }
            group.cancelAll()
            return result
        }
    }
}
