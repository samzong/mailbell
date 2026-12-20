@testable import mailbell
import UserNotifications
import XCTest

final class NotificationAuthorizationStateTests: XCTestCase {
    func testUnbundledStateCannotSubmit() {
        XCTAssertFalse(NotificationAuthorizationState.unbundled.canSubmit)
        XCTAssertEqual(NotificationAuthorizationState.unbundled.summary, "Unavailable outside app bundle")
    }

    func testDeniedStateCannotSubmit() {
        let state = NotificationAuthorizationState(isBundled: true, status: .denied)
        XCTAssertFalse(state.canSubmit)
        XCTAssertEqual(state.summary, "Denied")
    }

    func testProvisionalAuthorizationAllowsQuietDelivery() {
        let state = NotificationAuthorizationState(isBundled: true, status: .provisional)
        XCTAssertTrue(state.canSubmit)
    }

    func testAuthorizedStateCanSubmit() {
        let state = NotificationAuthorizationState(isBundled: true, status: .authorized)
        XCTAssertTrue(state.canSubmit)
        XCTAssertEqual(state.summary, "Allowed")
    }
}
