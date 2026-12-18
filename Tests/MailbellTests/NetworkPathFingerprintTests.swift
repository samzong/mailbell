@testable import mailbell
import XCTest

final class NetworkPathFingerprintTests: XCTestCase {
    func testInitialLaunchPathDoesNotTriggerReconnect() {
        let wifi = NetworkPathFingerprint(
            isSatisfied: true,
            interfaces: ["en0:wifi"],
            gateways: ["192.168.1.1"]
        )

        XCTAssertFalse(NetworkPathFingerprint.shouldReconnect(previous: nil, current: wifi))
    }

    func testOfflineToOnlineTriggersReconnect() {
        let offline = NetworkPathFingerprint(isSatisfied: false, interfaces: [], gateways: [])
        let wifi = NetworkPathFingerprint(
            isSatisfied: true,
            interfaces: ["en0:wifi"],
            gateways: ["192.168.1.1"]
        )

        XCTAssertTrue(NetworkPathFingerprint.shouldReconnect(previous: offline, current: wifi))
    }

    func testSatisfiedToSatisfiedVPNChangeTriggersReconnect() {
        let wifi = NetworkPathFingerprint(
            isSatisfied: true,
            interfaces: ["en0:wifi"],
            gateways: ["192.168.1.1"]
        )
        let wifiPlusVPN = NetworkPathFingerprint(
            isSatisfied: true,
            interfaces: ["en0:wifi", "utun4:other"],
            gateways: ["192.168.1.1"]
        )

        XCTAssertTrue(NetworkPathFingerprint.shouldReconnect(previous: wifi, current: wifiPlusVPN))
        XCTAssertTrue(NetworkPathFingerprint.shouldReconnect(previous: wifiPlusVPN, current: wifi))
    }

    func testSatisfiedToSatisfiedGatewayChangeTriggersReconnect() {
        let homeWifi = NetworkPathFingerprint(
            isSatisfied: true,
            interfaces: ["en0:wifi"],
            gateways: ["192.168.1.1"]
        )
        let officeWifi = NetworkPathFingerprint(
            isSatisfied: true,
            interfaces: ["en0:wifi"],
            gateways: ["10.0.0.1"]
        )

        XCTAssertTrue(NetworkPathFingerprint.shouldReconnect(previous: homeWifi, current: officeWifi))
    }

    func testInterfacePreferenceOrderChangeTriggersReconnect() {
        let wifiPreferred = NetworkPathFingerprint(
            isSatisfied: true,
            interfaces: ["en0:wifi", "en5:wired"],
            gateways: ["192.168.1.1", "10.0.0.1"]
        )
        let ethernetPreferred = NetworkPathFingerprint(
            isSatisfied: true,
            interfaces: ["en5:wired", "en0:wifi"],
            gateways: ["10.0.0.1", "192.168.1.1"]
        )

        XCTAssertTrue(NetworkPathFingerprint.shouldReconnect(previous: wifiPreferred, current: ethernetPreferred))
    }

    func testIdenticalSatisfiedPathInSameOrderDoesNotTriggerReconnect() {
        let first = NetworkPathFingerprint(
            isSatisfied: true,
            interfaces: ["en0:wifi", "utun4:other"],
            gateways: ["192.168.1.1", "10.0.0.1"]
        )
        let second = NetworkPathFingerprint(
            isSatisfied: true,
            interfaces: ["en0:wifi", "utun4:other"],
            gateways: ["192.168.1.1", "10.0.0.1"]
        )

        XCTAssertFalse(NetworkPathFingerprint.shouldReconnect(previous: first, current: second))
    }

    func testOnlineToOfflineDoesNotTriggerReconnect() {
        let wifi = NetworkPathFingerprint(
            isSatisfied: true,
            interfaces: ["en0:wifi"],
            gateways: ["192.168.1.1"]
        )
        let offline = NetworkPathFingerprint(isSatisfied: false, interfaces: [], gateways: [])

        XCTAssertFalse(NetworkPathFingerprint.shouldReconnect(previous: wifi, current: offline))
    }
}
