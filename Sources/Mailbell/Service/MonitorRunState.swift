import Foundation

/// Synchronizes `MailMonitor`'s run generation, active task, and active client
/// so superseded runs can never leak zombie sockets or publish stale state.
final class MonitorRunState: @unchecked Sendable {
    private struct RetiredRun {
        let task: Task<Void, Never>?
        let client: IMAPClient?
        let nextGeneration: Int
    }

    private let lock = NSLock()
    private var generation = 0
    private var task: Task<Void, Never>?
    private var client: IMAPClient?

    var currentGeneration: Int {
        lock.withLock { generation }
    }

    func isCurrent(_ candidate: Int) -> Bool {
        lock.withLock { generation == candidate }
    }

    func beginNewRun() -> Int {
        let retired: RetiredRun = lock.withLock {
            generation &+= 1
            let result = RetiredRun(task: task, client: client, nextGeneration: generation)
            task = nil
            client = nil
            return result
        }
        retired.task?.cancel()
        retired.client?.disconnect()
        return retired.nextGeneration
    }

    func retireCurrentRun() {
        _ = beginNewRun()
    }

    func attachTask(_ newTask: Task<Void, Never>, for expectedGeneration: Int) {
        let shouldCancel: Bool = lock.withLock {
            guard generation == expectedGeneration else { return true }
            task = newTask
            return false
        }
        if shouldCancel {
            newTask.cancel()
        }
    }

    func attachClient(_ newClient: IMAPClient, for expectedGeneration: Int) -> Bool {
        lock.withLock {
            guard generation == expectedGeneration else { return false }
            client = newClient
            return true
        }
    }

    func disconnectActiveClient() {
        let active: IMAPClient? = lock.withLock {
            let current = client
            client = nil
            return current
        }
        active?.disconnect()
    }

    func disconnectActiveClient(for expectedGeneration: Int) {
        let active: IMAPClient? = lock.withLock {
            guard generation == expectedGeneration else { return nil }
            let current = client
            client = nil
            return current
        }
        active?.disconnect()
    }
}
