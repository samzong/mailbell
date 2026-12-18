import AppKit
import Foundation
import Network

/// Captures the active network route shape so VPN toggles and Wi-Fi/Ethernet
/// handoffs (`satisfied -> satisfied` with changed interfaces or gateways)
/// trigger reconnects instead of leaving half-open sockets behind.
struct NetworkPathFingerprint: Equatable, Sendable {
    let isSatisfied: Bool
    let interfaces: [String]
    let gateways: [String]
    let isExpensive: Bool
    let isConstrained: Bool

    init(
        isSatisfied: Bool,
        interfaces: [String],
        gateways: [String],
        isExpensive: Bool = false,
        isConstrained: Bool = false
    ) {
        self.isSatisfied = isSatisfied
        // Preserve Apple's preference ordering from `NWPath.availableInterfaces`
        // and `NWPath.gateways` so Wi-Fi <-> Ethernet priority changes trigger reconnects.
        self.interfaces = interfaces
        self.gateways = gateways
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }

    init(path: NWPath) {
        let ifaceNames = path.availableInterfaces.map { "\($0.name):\(Self.interfaceKind($0.type))" }
        let gatewayNames = path.gateways.map { String(describing: $0) }
        self.init(
            isSatisfied: path.status == .satisfied,
            interfaces: ifaceNames,
            gateways: gatewayNames,
            isExpensive: path.isExpensive,
            isConstrained: path.isConstrained
        )
    }

    /// Returns true when the new path is usable and differs from the last
    /// observed path (offline recovery, Wi-Fi switch, or VPN connect/disconnect).
    /// Returns false for the initial launch observation (`previous == nil`).
    static func shouldReconnect(
        previous: NetworkPathFingerprint?,
        current: NetworkPathFingerprint
    ) -> Bool {
        guard current.isSatisfied, let previous else { return false }
        return previous != current
    }

    private static func interfaceKind(_ type: NWInterface.InterfaceType) -> String {
        switch type {
        case .wifi: return "wifi"
        case .wiredEthernet: return "wired"
        case .cellular: return "cellular"
        case .loopback: return "loopback"
        case .other: return "other"
        @unknown default: return "unknown"
        }
    }
}

/// Thread-safe holder for `NSWorkspace` notification observer tokens so `deinit`
/// can unregister them cleanly.
final class WorkspaceObserverBox: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [NSObjectProtocol] = []

    func add(_ token: NSObjectProtocol) {
        lock.withLock { tokens.append(token) }
    }

    func removeAll() {
        let existing: [NSObjectProtocol] = lock.withLock {
            let current = tokens
            tokens.removeAll()
            return current
        }
        for token in existing {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
    }
}

extension AccountSupervisor {
    static let defaultReconnectDebounceNanoseconds: UInt64 = 500_000_000
    static let defaultStaggerStepNanoseconds: UInt64 = 250_000_000
    static let defaultStaggerJitterRange: ClosedRange<UInt64> = 0...150_000_000

    func setupNetworkMonitoring() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let fingerprint = NetworkPathFingerprint(path: path)
            Task { @MainActor in
                self?.handlePathUpdate(fingerprint)
            }
        }
        pathMonitor.start(queue: pathQueue)
    }

    func handlePathUpdate(_ fingerprint: NetworkPathFingerprint) {
        let shouldReconnect = NetworkPathFingerprint.shouldReconnect(
            previous: lastPathFingerprint,
            current: fingerprint
        )
        lastPathFingerprint = fingerprint
        if shouldReconnect {
            Log.info("Network path changed; scheduling staggered account reconnects.")
            scheduleReconnectAll(debounceNanoseconds: Self.defaultReconnectDebounceNanoseconds)
        }
    }

    func setupSleepWakeObservers() {
        let sleepToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                Log.info("System going to sleep; suspending active IMAP sessions.")
                self?.suspendAllForSleep()
            }
        }
        workspaceObservers.add(sleepToken)

        let wakeToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                Log.info("System woke; scheduling staggered account reconnects.")
                self?.scheduleReconnectAll(debounceNanoseconds: Self.defaultReconnectDebounceNanoseconds)
            }
        }
        workspaceObservers.add(wakeToken)
    }

    func suspendAllForSleep() {
        reconnectAllTask?.cancel()
        reconnectAllTask = nil
        for monitor in monitors.values {
            monitor.suspendForSleep()
        }
    }

    func forceReconnectAll() {
        scheduleReconnectAll(debounceNanoseconds: 0)
    }

    /// Coalesces overlapping reconnect triggers (wake + multi-event VPN/Wi-Fi
    /// path updates) into one linear staggered pass across enabled accounts.
    func scheduleReconnectAll(debounceNanoseconds: UInt64) {
        let enabledAccountIDs = accounts.filter(\.isEnabled).map(\.id)
        reconnectAllTask?.cancel()
        guard !enabledAccountIDs.isEmpty else {
            reconnectAllTask = nil
            publish()
            return
        }

        reconnectAllTask = Task { @MainActor [weak self, enabledAccountIDs] in
            if debounceNanoseconds > 0 {
                do {
                    try await Task.sleep(nanoseconds: debounceNanoseconds)
                } catch {
                    return
                }
            }
            for (index, accountID) in enabledAccountIDs.enumerated() {
                if index > 0 {
                    let delay = Self.defaultStaggerStepNanoseconds
                        + UInt64.random(in: Self.defaultStaggerJitterRange)
                    do {
                        try await Task.sleep(nanoseconds: delay)
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled else { return }
                self?.reconnectIfSessionExists(accountID: accountID)
            }
        }
        publish()
    }

    /// Starts enabled accounts with linear stagger after the first account so
    /// launching with 8-10 accounts does not create a simultaneous TLS burst.
    func startEnabledAccounts() {
        let enabledAccounts = accounts.filter(\.isEnabled)
        reconnectAllTask?.cancel()
        guard !enabledAccounts.isEmpty else {
            publish()
            return
        }

        guard let first = enabledAccounts.first else {
            publish()
            return
        }
        start(first)
        publish()

        let remainingIDs = enabledAccounts.dropFirst().map(\.id)
        guard !remainingIDs.isEmpty else { return }

        reconnectAllTask = Task { @MainActor [weak self, remainingIDs] in
            for accountID in remainingIDs {
                let delay = Self.defaultStaggerStepNanoseconds
                    + UInt64.random(in: Self.defaultStaggerJitterRange)
                do {
                    try await Task.sleep(nanoseconds: delay)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self,
                      let account = self.accounts.first(where: { $0.id == accountID && $0.isEnabled }) else {
                    continue
                }
                self.start(account)
                self.publish()
            }
        }
    }
}
