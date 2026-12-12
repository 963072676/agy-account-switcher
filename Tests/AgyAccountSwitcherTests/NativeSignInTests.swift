import XCTest
@testable import AgyAccountSwitcher

final class NativeSignInTests: XCTestCase {
    private let target = "target@example.test"
    private let client = "example.apps.googleusercontent.com"

    private func nativeURL(_ extra: [URLQueryItem] = []) -> String {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "accounts.google.com"
        components.path = "/signin/oauth/v3/firstparty/nativeapp"
        components.queryItems = [
            URLQueryItem(name: "client_id", value: client),
            URLQueryItem(name: "flowName", value: "GeneralOAuthFlow"),
            URLQueryItem(name: "authuser", value: "0"),
            URLQueryItem(name: "part", value: "fixture"),
            URLQueryItem(name: "as", value: "fixture"),
            URLQueryItem(name: "requestPath", value: "/signin/oauth/v3/consent")
        ] + extra
        return components.url!.absoluteString
    }

    func testSourceConfirmationRequiresOneUnambiguousGooglePage() {
        XCTAssertTrue(NativeSignIn.matchesURL(nativeURL(), clientID: client))
        XCTAssertFalse(NativeSignIn.matchesURL(nativeURL(), clientID: "other.apps.googleusercontent.com"))
        XCTAssertFalse(NativeSignIn.matchesURL(nativeURL([URLQueryItem(name: "client_id", value: client)]), clientID: client))
        XCTAssertFalse(NativeSignIn.matchesURL(nativeURL() + "#different", clientID: client))
        XCTAssertFalse(NativeSignIn.matchesURL(nativeURL().replacingOccurrences(of: "accounts.google.com", with: "accounts.google.com.example.test"), clientID: client))
        XCTAssertFalse(NativeSignIn.knownClient(client))
    }

    func testChromeEmptyFragmentIsAcceptedOnlyForTheSourceConfirmationPage() {
        XCTAssertTrue(NativeSignIn.matchesURL(nativeURL() + "#", clientID: client))
        XCTAssertFalse(NativeSignIn.matchesURL(nativeURL() + "##", clientID: client))
        XCTAssertFalse(NativeSignIn.matchesURL(nativeURL() + "#state=other", clientID: client))
        XCTAssertFalse(NativeSignIn.matchesURL(nativeURL() + "#", clientID: "other"))
    }

    func testSourceConfirmationRequiresTargetIdentityAndNoExtraPermission() {
        let heading = "确定您是从 Google 下载了此应用"
        let labels = [heading, "Google Antigravity", "登录"]
        XCTAssertTrue(NativeSignIn.matchesContent(headings: [heading], labels: labels, emails: [target], target: target))
        XCTAssertFalse(NativeSignIn.matchesContent(headings: [heading], labels: labels, emails: [target, "other@example.test"], target: target))
        XCTAssertFalse(NativeSignIn.matchesContent(headings: ["other"], labels: labels, emails: [target], target: target))
        XCTAssertFalse(NativeSignIn.matchesContent(headings: [heading, heading], labels: labels, emails: [target], target: target))
        XCTAssertFalse(NativeSignIn.matchesContent(headings: [heading], labels: labels + ["允许访问权限"], emails: [target], target: target))
        XCTAssertFalse(NativeSignIn.matchesContent(headings: [heading], labels: labels + ["请输入验证码"], emails: [target], target: target))
    }

    func testSourceConfirmationRequiresTheExpectedRequestAndPKCE() {
        let scopes = Set(["cloud-platform", "userinfo.email", "userinfo.profile", "cclog", "experimentsandconfigs", "aicode"].map { "https://www.googleapis.com/auth/" + $0 })
        let destination = URLComponents(string: "http://localhost:12345/auth/callback")!
        let challenge = String(repeating: "A", count: 43)
        XCTAssertTrue(NativeSignIn.matchesRequest(scopes: scopes, destination: destination, challenge: challenge, method: "S256"))
        XCTAssertFalse(NativeSignIn.matchesRequest(scopes: scopes.union(["https://www.googleapis.com/auth/drive"]), destination: destination, challenge: challenge, method: "S256"))
        XCTAssertFalse(NativeSignIn.matchesRequest(scopes: scopes, destination: URLComponents(string: "http://other.test:12345/auth/callback")!, challenge: challenge, method: "S256"))
        XCTAssertFalse(NativeSignIn.matchesRequest(scopes: scopes, destination: destination, challenge: challenge, method: "plain"))
        XCTAssertFalse(NativeSignIn.matchesRequest(scopes: scopes, destination: destination, challenge: "too-short", method: "S256"))
    }
}
