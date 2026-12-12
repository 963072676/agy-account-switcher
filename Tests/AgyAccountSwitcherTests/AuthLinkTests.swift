import XCTest
@testable import AgyAccountSwitcher

final class AuthLinkTests: XCTestCase {
    private func makeURL(host: String = "accounts.google.com", redirect: String = "http://127.0.0.1:12345/auth/callback", extra: [URLQueryItem] = []) -> String {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/o/oauth2/v2/auth"
        components.queryItems = [
            URLQueryItem(name: "client_id", value: "synthetic.apps.googleusercontent.com"),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "state", value: "synthetic-state-1234567890")
        ] + extra
        return components.url!.absoluteString
    }

    func testAcceptsOriginalGoogleAuthorizationLinkWithoutRewriting() throws {
        let original = makeURL()
        let link = try XCTUnwrap(AuthLink(original))
        XCTAssertEqual(link.url.absoluteString, original)
        XCTAssertEqual(link.clientID, "synthetic.apps.googleusercontent.com")
        XCTAssertEqual(link.state, "synthetic-state-1234567890")
    }

    func testRejectsUntrustedHostsRedirectsAndAmbiguousOAuthParameters() {
        XCTAssertNil(AuthLink(makeURL(host: "accounts.google.com.example.test")))
        XCTAssertNil(AuthLink(makeURL(redirect: "https://attacker.example.test/callback")))
        XCTAssertNil(AuthLink(makeURL(redirect: "http://localhost.attacker.example.test/callback")))
        XCTAssertNil(AuthLink(makeURL(extra: [URLQueryItem(name: "client_id", value: "other.apps.googleusercontent.com")])))
        XCTAssertNil(AuthLink(makeURL(extra: [URLQueryItem(name: "state", value: "other-state")])))
        XCTAssertNil(AuthLink(makeURL() + "\nextra"))
        XCTAssertNil(AuthLink(makeURL() + "#"))
    }

    func testAutomaticConsentRequiresOnlyRecognizedAntigravityScopes() throws {
        let routine = URLQueryItem(name: "scope", value: "openid email https://www.googleapis.com/auth/aicode")
        let broad = URLQueryItem(name: "scope", value: "openid https://www.googleapis.com/auth/aicode https://www.googleapis.com/auth/drive")
        XCTAssertTrue(try XCTUnwrap(AuthLink(makeURL(extra: [routine]))).routineConsentAllowed)
        XCTAssertFalse(try XCTUnwrap(AuthLink(makeURL(extra: [broad]))).routineConsentAllowed)
        XCTAssertFalse(try XCTUnwrap(AuthLink(makeURL())).routineConsentAllowed)
        XCTAssertNil(AuthLink(makeURL(extra: [routine, routine])))
    }

    func testBrowserBindingRequiresSameTrustedRequestChain() {
        let state = "synthetic-state-1234567890"
        let client = "synthetic.apps.googleusercontent.com"
        func url(_ items: [URLQueryItem], host: String = "accounts.google.com") -> String {
            var components = URLComponents()
            components.scheme = "https"
            components.host = host
            components.path = "/signin/oauth/chooser"
            components.queryItems = items
            return components.url!.absoluteString
        }
        let stateItem = URLQueryItem(name: "state", value: state)
        let clientItem = URLQueryItem(name: "client_id", value: client)
        func matches(_ raw: String) -> Bool { GoogleOAuthBinding.matches(raw, state: state, clientID: client) }
        XCTAssertTrue(matches(url([stateItem, clientItem])))
        XCTAssertTrue(matches(url([stateItem, URLQueryItem(name: "continue", value: url([clientItem]))])))
        XCTAssertFalse(matches(url([URLQueryItem(name: "a", value: url([stateItem])), URLQueryItem(name: "b", value: url([clientItem]))])))
        XCTAssertFalse(matches(url([stateItem, URLQueryItem(name: "continue", value: url([clientItem], host: "attacker.example"))])))
        XCTAssertFalse(matches(url([stateItem, URLQueryItem(name: "state", value: "other"), clientItem])))
        XCTAssertFalse(matches(url([URLQueryItem(name: "state", value: "other-state-1234567890"), clientItem])))
        XCTAssertFalse(matches(url([stateItem, clientItem], host: "accounts.google.com.attacker.example")))
    }

    func testGoogleChooserRecognizesExactLocalizedAntigravityLabels() {
        XCTAssertTrue(GoogleChooserPolicy.identifiesAntigravity("Google Antigravity"))
        XCTAssertTrue(GoogleChooserPolicy.identifiesAntigravity("继续前往 Google Antigravity"))
        XCTAssertTrue(GoogleChooserPolicy.identifiesAntigravity("繼續前往 Google Antigravity"))
        XCTAssertFalse(GoogleChooserPolicy.identifiesAntigravity("Google OAuth 2.0 Playground"))
        XCTAssertFalse(GoogleChooserPolicy.identifiesAntigravity("Not Google Antigravity"))
    }

    func testGoogleVerificationScreensAreLeftToTheUser() {
        XCTAssertFalse(GoogleChooserPolicy.requiresHumanVerification(["选择账号", "Google Antigravity"]))
        XCTAssertTrue(GoogleChooserPolicy.requiresHumanVerification(["使用通行密钥登录"]))
        XCTAssertTrue(GoogleChooserPolicy.requiresHumanVerification(["请输入验证码"]))
        XCTAssertTrue(GoogleChooserPolicy.requiresHumanVerification(["Use your security key"]))
        XCTAssertTrue(GoogleChooserPolicy.requiresHumanVerification(["Verify it’s you"]))
    }
}
