import AppKit
import XCTest
import ApplicationServices
@testable import AgyAccountSwitcher

final class ControllerRegressionTests: XCTestCase {
    @MainActor
    func testInvalidRequestReturnsActionableStatusWithoutStarting() {
        let controller = DesktopSwitchController()
        controller.start(email: "invalid", chromeProfileDirectory: "Profile 2")
        XCTAssertFalse(controller.isRunning)
        XCTAssertTrue(controller.needsUserAction)
        XCTAssertEqual(controller.status, "请输入完整的 Google 账号邮箱。")
    }

    @MainActor
    func testPermissionRecoveryClearsOnlyThePermissionErrorWithoutStartingSwitch() {
        let controller = DesktopSwitchController(isAccessibilityTrusted: { false })
        controller.start(email: "example@example.com", chromeProfileDirectory: "Default")
        XCTAssertTrue(controller.needsUserAction)
        XCTAssertTrue(controller.status.contains("需要辅助功能权限"))

        controller.accessibilityTrustDidChange(false)
        XCTAssertTrue(controller.needsUserAction)
        controller.accessibilityTrustDidChange(true)
        XCTAssertFalse(controller.needsUserAction)
        XCTAssertFalse(controller.isRunning)
        XCTAssertEqual(controller.status, "辅助功能已授权，请重新选择账号。")

        controller.start(email: "invalid", chromeProfileDirectory: "Default")
        controller.accessibilityTrustDidChange(true)
        XCTAssertTrue(controller.needsUserAction)
        XCTAssertEqual(controller.status, "请输入完整的 Google 账号邮箱。")
    }

    func testProfileButtonIdentificationRejectsAmbiguousOrDestructiveLabels() {
        XCTAssertTrue(AccountNavigationPolicy.isProfileButton(role: "AXButton", labels: ["Example example@example.com"], emailCount: 1))
        XCTAssertFalse(AccountNavigationPolicy.isProfileButton(role: "AXLink", labels: ["example@example.com"], emailCount: 1))
        XCTAssertFalse(AccountNavigationPolicy.isProfileButton(role: "AXButton", labels: ["Example example@example.com"], emailCount: 2))
        XCTAssertFalse(AccountNavigationPolicy.isProfileButton(role: "AXButton", labels: ["删除 example@example.com"], emailCount: 1))
        XCTAssertFalse(AccountNavigationPolicy.isProfileButton(role: "AXButton", labels: ["Sign out example@example.com"], emailCount: 1))
    }

    func testUnavailableAccessibilityReadsCannotEstablishUniqueness() {
        XCTAssertFalse(AccessibilityAttributePolicy.isUncertain(.success))
        XCTAssertFalse(AccessibilityAttributePolicy.isUncertain(.noValue))
        XCTAssertFalse(AccessibilityAttributePolicy.isUncertain(.attributeUnsupported))
        XCTAssertTrue(AccessibilityAttributePolicy.isUncertain(.cannotComplete))
        XCTAssertTrue(AccessibilityAttributePolicy.isUncertain(.invalidUIElement))
    }

    func testRequestsElectronAccessibilityAndKeepsUsableTreeOnUnsupportedSetter() {
        var calls: [(String, Bool)] = []
        let result = ElectronAccessibility.request { name, value in
            calls.append((name, value))
            return .attributeUnsupported
        }
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.0, "AXManualAccessibility")
        XCTAssertEqual(calls.first?.1, true)
        XCTAssertEqual(result, .attributeUnsupported)
        XCTAssertNil(ElectronAccessibility.failure(activation: result, hasWebArea: true))
        XCTAssertEqual(ElectronAccessibility.failure(activation: result, hasWebArea: false),
                       .electronUnavailable(AXError.attributeUnsupported.rawValue))
        XCTAssertNil(ElectronAccessibility.failure(activation: .success, hasWebArea: false))
    }

    func testAutomaticStallDeadlineResetsOnlyAfterProgress() {
        var progress = SwitchProgress(now: 100)
        XCTAssertFalse(progress.stalled(now: 124.9))
        XCTAssertTrue(progress.stalled(now: 125))
        progress.advance(now: 125)
        XCTAssertFalse(progress.stalled(now: 149.9))
        XCTAssertTrue(progress.stalled(now: 150))
    }

    func testHubOriginRequiresOwnedLoopbackPortOrBundleFile() {
        let root = "/Applications/Fixture.app"
        let ports: Set<UInt16> = [12345]
        func trusts(_ url: String) -> Bool {
            DesktopOriginPolicy.trusts(url, bundlePath: root, ports: ports)
        }
        XCTAssertTrue(trusts("https://127.0.0.1:12345/"))
        XCTAssertFalse(trusts("https://127.0.0.1:12346/"))
        XCTAssertFalse(trusts("http://127.0.0.1:12345/"))
        XCTAssertFalse(trusts("https://127.0.0.1.example.test:12345/"))
        XCTAssertFalse(trusts("https://user@127.0.0.1:12345/"))
        XCTAssertTrue(trusts("file:///Applications/Fixture.app/Contents/Resources/index.html"))
        XCTAssertFalse(trusts("file:///Applications/Fixture.app/Contents/../../other/index.html"))
        XCTAssertFalse(trusts("file:///Applications/Fixture.app.evil/Contents/index.html"))
    }

    func testChromeProfileAndURLAreOneLaunchRequest() throws {
        let url = try XCTUnwrap(URL(string: "https://accounts.google.com/o/oauth2/auth?state=fixture"))
        XCTAssertTrue(ChromeLaunchPolicy.validProfile("Profile 2"))
        XCTAssertEqual(ChromeLaunchPolicy.arguments(profile: "Profile 2", url: url),
                       ["--profile-directory=Profile 2", url.absoluteString])
        for invalid in ["", ".", "..", "guest profile", "SYSTEM PROFILE", "../Profile", "Profile\n2", " Profile 2"] {
            XCTAssertFalse(ChromeLaunchPolicy.validProfile(invalid))
        }
    }

    func testLateChromeCompletionCannotOverwriteTimeout() {
        var results: [Bool] = []
        let completion = OneShotResult { results.append($0) }
        completion.resolve(false)
        completion.resolve(true)
        XCTAssertEqual(results, [false])
    }

    func testInvalidCopiedLinkStillRestoresSnapshotUnlessClipboardChangedAgain() {
        let invalid = "not a Google authorization link"
        XCTAssertNil(AuthLink(invalid))
        XCTAssertTrue(CopiedLinkPolicy.shouldRestore(before: 10, copied: 11, current: 11,
                                                     copiedValue: invalid, currentValue: invalid))
        XCTAssertFalse(CopiedLinkPolicy.shouldRestore(before: 10, copied: 12, current: 12,
                                                      copiedValue: invalid, currentValue: invalid))
        XCTAssertFalse(CopiedLinkPolicy.shouldRestore(before: 10, copied: 11, current: 12,
                                                      copiedValue: invalid, currentValue: invalid))
        XCTAssertFalse(CopiedLinkPolicy.shouldRestore(before: 10, copied: 11, current: 11,
                                                      copiedValue: invalid, currentValue: "different"))
    }

    @MainActor
    func testClipboardPreflightIsReadOnlyAndRejectsOversizedContent() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        XCTAssertNotNil(ClipboardSnapshot.capture(from: board))
        board.setString("test", forType: .string)
        let count = board.changeCount
        XCTAssertNotNil(ClipboardSnapshot.capture(from: board))
        XCTAssertEqual(board.changeCount, count)
        XCTAssertEqual(board.string(forType: .string), "test")
        board.clearContents()
        let type = NSPasteboard.PasteboardType("test.agy.binary")
        XCTAssertTrue(board.setData(Data(count: 16 * 1024 * 1024 + 1), forType: type))
        let largeCount = board.changeCount
        XCTAssertNil(ClipboardSnapshot.capture(from: board))
        XCTAssertEqual(board.changeCount, largeCount)
    }
}
