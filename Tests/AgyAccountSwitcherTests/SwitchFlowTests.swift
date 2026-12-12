import XCTest
@testable import AgyAccountSwitcher

final class SwitchFlowTests: XCTestCase {
    typealias Result = DesktopAccessibility.DesktopResult
    let old = "old@example.test"
    let new = "new@example.test"

    func testReadOnlyCheckCanNeverRequestLogout() {
        var flow = SwitchFlow(target: nil)
        XCTAssertEqual(flow.step, .inspect(allowSettings: true, allowAccount: true))
        _ = flow.accept(.pressedSettings)
        XCTAssertEqual(flow.step, .inspect(allowSettings: false, allowAccount: true))
        _ = flow.accept(.pressedAccount)
        XCTAssertEqual(flow.accept(.signedIn(old)), .checked(old))
        XCTAssertEqual(flow.step, .inspect(allowSettings: false, allowAccount: false))
        XCTAssertEqual(flow.accept(.signedOut), .checked(nil))
        XCTAssertEqual(flow.phase, .inspect)
    }

    func testAlreadySignedInIsANoOpEvenWithCaseDifferences() {
        var flow = SwitchFlow(target: new.uppercased())
        XCTAssertEqual(flow.accept(.signedIn(new)), .alreadyCurrent(new))
        XCTAssertEqual(flow.phase, .inspect)
    }

    func testOnlyOneLogoutAndOnlyForPreflightIdentity() {
        var flow = SwitchFlow(target: new)
        _ = flow.accept(.signedIn(old))
        XCTAssertEqual(flow.step, .signOut(expected: old))
        _ = flow.accept(.pressedSignOut)
        XCTAssertEqual(flow.step, .waitForSignOut(allowConfirmation: true))
        _ = flow.accept(.pressedConfirmation)
        XCTAssertEqual(flow.step, .waitForSignOut(allowConfirmation: false))
        _ = flow.accept(.signedOut)
        XCTAssertEqual(flow.step, .signIn(allowPress: true))
        _ = flow.accept(.pressedSignIn)
        XCTAssertEqual(flow.step, .signIn(allowPress: false))
        _ = flow.accept(.copyAvailable)
        flow.browserOpened()
        XCTAssertEqual(flow.phase, .verify)
        XCTAssertEqual(flow.step, .inspect(allowSettings: true, allowAccount: true))
        XCTAssertEqual(flow.accept(.signedIn(new)), .verified(new))
    }

    func testResumeFromSignedOutAndDetectManualLoginDuringCopy() {
        var flow = SwitchFlow(target: new)
        _ = flow.accept(.signedOut)
        _ = flow.accept(.copyAvailable)
        XCTAssertEqual(flow.phase, .copy)
        XCTAssertEqual(flow.accept(.signedIn(new)), .verified(new))
    }

    func testWrongAccountStopsAfterTwoConsistentReadsAndNeverSignsOutAgain() {
        var flow = SwitchFlow(target: new)
        _ = flow.accept(.signedOut)
        _ = flow.accept(.copyAvailable)
        flow.browserOpened()
        XCTAssertNotEqual(flow.accept(.signedIn(old)), .mismatch(old))
        _ = flow.accept(.waiting)
        XCTAssertNotEqual(flow.accept(.signedIn(old)), .mismatch(old))
        XCTAssertEqual(flow.accept(.signedIn(old)), .mismatch(old))
        XCTAssertEqual(flow.phase, .verify)
    }

    func testTransientDesktopFailuresDoNotTerminateBrowserPhase() {
        var flow = SwitchFlow(target: new)
        _ = flow.accept(.signedOut)
        _ = flow.accept(.copyAvailable)
        flow.browserOpened()
        for state in [Result.treeFailure(.noWindows), .unverifiedHub, .ambiguousAccount, .waiting, .signedOut] {
            _ = flow.accept(state)
            XCTAssertEqual(flow.phase, .verify)
            XCTAssertTrue(flow.phase.interactive)
        }
        XCTAssertEqual(flow.accept(.signedIn(new)), .verified(new))
    }

    func testAmbiguousAccountAndIdentityChangesDoNotAdvance() {
        var flow = SwitchFlow(target: new)
        guard case .blocked = flow.accept(.ambiguousAccount) else { return XCTFail() }
        XCTAssertEqual(flow.phase, .inspect)
        _ = flow.accept(.signedIn(old))
        guard case .failed = flow.accept(.identityChanged) else { return XCTFail() }
    }

    func testChooserDoesNotConfuseAccountWithConsentPage() {
        for heading in ["选择账号", "选择帐号", "選擇帳戶", "Choose an account"] {
            XCTAssertTrue(GoogleChooserPolicy.isChooser([heading, "Google Antigravity"]))
        }
        for heading in ["登录", "Continue", "确定您是从 Google 下载了此应用", "权限"] {
            XCTAssertFalse(GoogleChooserPolicy.isChooser([heading, "Google Antigravity"]))
        }
    }

    func testValidationRejectsHiddenOrReservedProfiles() {
        for name in [".cache", "Guest Profile", "system profile", ".", "../xyz"] {
            XCTAssertFalse(ChromeLaunchPolicy.validProfile(name))
        }
    }

    func testKnownLoginErrorsAreShownAndExistingErrorCanBeRecovered() {
        XCTAssertEqual(DesktopLoginError.detect(labels: ["Your current account is not eligible for Antigravity, because it is not currently available in your location."]), .location)
        XCTAssertEqual(DesktopLoginError.detect(labels: ["Please verify your account, then sign in again to continue."]), .verification)
        XCTAssertEqual(DesktopLoginError.detect(labels: ["There was an unexpected issue setting up your account.", "context deadline exceeded"]), .expired)
        XCTAssertNil(DesktopLoginError.detect(labels: ["Welcome to Antigravity"]))

        var flow = SwitchFlow(target: new)
        _ = flow.accept(.loginError(.location))
        XCTAssertEqual(flow.step, .recover(.location))
        _ = flow.accept(.pressedRecovery)
        XCTAssertEqual(flow.step, .signIn(allowPress: true))
        _ = flow.accept(.copyAvailable)
        flow.browserOpened()
        XCTAssertEqual(flow.accept(.loginError(.verification)), .failed(DesktopLoginError.verification.message))
        XCTAssertEqual(flow.phase, .verify)

        var readOnly = SwitchFlow(target: nil)
        XCTAssertEqual(readOnly.accept(.loginError(.location)), .failed(DesktopLoginError.location.message))
        XCTAssertEqual(readOnly.phase, .inspect)
    }

    func testContinueWithDifferentAccountWaitsForOldErrorToDisappearOnlyOnce() {
        XCTAssertTrue(DesktopLoginError.switchAccountLabels.contains("continue with different account"))
        XCTAssertTrue(DesktopLoginError.switchAccountLabels.contains("使用其他账号继续"))
        XCTAssertFalse(DesktopLoginError.switchAccountLabels.contains("continue"))
        var flow = SwitchFlow(target: new)
        _ = flow.accept(.loginError(.expired))
        _ = flow.accept(.pressedRecovery)
        XCTAssertEqual(flow.accept(.loginError(.expired)), .idle)
        XCTAssertEqual(flow.step, .signIn(allowPress: true))
        _ = flow.accept(.pressedSignIn)
        XCTAssertEqual(flow.accept(.loginError(.expired)), .failed(DesktopLoginError.expired.message))
    }

    func testSpecificDesktopErrorOverridesGenericHeading() {
        XCTAssertEqual(DesktopLoginError.detect(labels: ["账号暂不符合使用条件", "当前所在位置暂不可用"]), .location)
        XCTAssertEqual(DesktopLoginError.detect(labels: ["设置账号时出现意外", "登录超时"]), .expired)
        XCTAssertEqual(DesktopLoginError.detect(labels: ["设置账号时出现意外", "请验证您的账号"]), .verification)
        XCTAssertEqual(DesktopLoginError.detect(labels: ["Sorry, this account is ineligible to use Antigravity"]), .ineligible)
    }
}
