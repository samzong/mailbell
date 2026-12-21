import Foundation
@testable import mailbell
import XCTest

final class OAuthConfigAndClientTests: XCTestCase {
    func testLoadsWithoutClientSecret() {
        let config = OAuthConfig.load(
            environment: ["MAILBELL_GOOGLE_CLIENT_ID": "client-123.apps.googleusercontent.com"]
        )

        XCTAssertEqual(config?.clientID, "client-123.apps.googleusercontent.com")
        XCTAssertNil(config?.clientSecret)
    }

    func testLoadsWithClientSecret() {
        let config = OAuthConfig.load(
            environment: [
                "MAILBELL_GOOGLE_CLIENT_ID": "client-123.apps.googleusercontent.com",
                "MAILBELL_GOOGLE_CLIENT_SECRET": "secret-xyz"
            ]
        )

        XCTAssertEqual(config?.clientID, "client-123.apps.googleusercontent.com")
        XCTAssertEqual(config?.clientSecret, "secret-xyz")
    }

    func testBundleOverridesEnvironmentAndDotEnv() {
        let config = OAuthConfig.load(
            bundleClientID: "bundle-id",
            bundleClientSecret: "bundle-secret",
            environment: ["MAILBELL_GOOGLE_CLIENT_ID": "env-id"],
            dotEnv: ["MAILBELL_GOOGLE_CLIENT_ID": "dotenv-id"]
        )

        XCTAssertEqual(config?.clientID, "bundle-id")
        XCTAssertEqual(config?.clientSecret, "bundle-secret")
    }

    func testTokenFormIncludesClientSecretWhenPresent() {
        let client = OAuthClient(config: OAuthConfig(clientID: "cid", clientSecret: "csecret"))

        let form = client.tokenForm(["grant_type": "refresh_token"])

        XCTAssertEqual(form["client_secret"], "csecret")
        XCTAssertEqual(form["grant_type"], "refresh_token")
    }

    func testTokenFormOmitsClientSecretWhenNil() {
        let client = OAuthClient(config: OAuthConfig(clientID: "cid", clientSecret: nil))

        let form = client.tokenForm(["grant_type": "refresh_token"])

        XCTAssertNil(form["client_secret"])
    }

    func testRandomURLSafeStringThrowsWhenSecRandomFails() {
        XCTAssertThrowsError(
            try OAuthClient.randomURLSafeString(count: 32) { _, _ in errSecAllocate }
        ) { error in
            XCTAssertEqual(error as? OAuthClient.OAuthError, .secureRandomUnavailable)
        }
    }

    func testSanitizedTokenEndpointDetailExtractsOnlyErrorCode() {
        let body = #"{"error":"invalid_grant","error_description":"sensitive detail"}"#
        let detail = OAuthClient.sanitizedTokenEndpointDetail(statusCode: 400, body: body)

        XCTAssertEqual(detail, "OAuth token endpoint returned invalid_grant (HTTP 400).")
        XCTAssertFalse(detail.contains("sensitive detail"))
    }
}
