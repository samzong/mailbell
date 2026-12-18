import Foundation

/// Resettable inactivity watchdog that cancels an `IMAPClientTransport` if no
/// progress is reported within `timeout` seconds.
final class IMAPActivityWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private let timeout: TimeInterval
    private let onTimeout: @Sendable () -> Void
    private var timerTask: Task<Void, Never>?
    private var stopped = false
    private var didTimeOut = false
    private var generation = 0

    init(timeout: TimeInterval, onTimeout: @escaping @Sendable () -> Void) {
        self.timeout = max(timeout, 0)
        self.onTimeout = onTimeout
    }

    var isTimedOut: Bool {
        lock.withLock { didTimeOut }
    }

    /// Starts or resets the inactivity timer.
    func touch() {
        let previous: Task<Void, Never>? = lock.withLock {
            guard !stopped else { return nil }
            generation += 1
            let currentGeneration = generation
            let oldTask = timerTask
            let nanoseconds = UInt64(timeout * 1_000_000_000)
            timerTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard !Task.isCancelled else { return }
                self?.fire(generation: currentGeneration)
            }
            return oldTask
        }
        previous?.cancel()
    }

    func cancel() {
        let task: Task<Void, Never>? = lock.withLock {
            stopped = true
            let current = timerTask
            timerTask = nil
            return current
        }
        task?.cancel()
    }

    private func fire(generation expectedGeneration: Int) {
        let shouldTrigger: Bool = lock.withLock {
            guard !stopped, generation == expectedGeneration else { return false }
            stopped = true
            didTimeOut = true
            timerTask = nil
            return true
        }
        if shouldTrigger {
            onTimeout()
        }
    }
}

/// Ensures `DONE` is sent at most once per IDLE, even when the re-arm timeout
/// and an untagged server line race to terminate IDLE.
actor IMAPDoneGate {
    private var claimed = false

    func claim() -> Bool {
        if claimed { return false }
        claimed = true
        return true
    }
}
