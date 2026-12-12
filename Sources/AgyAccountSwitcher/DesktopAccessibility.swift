import Foundation
import AppKit
import ApplicationServices
import Darwin
import CryptoKit

enum DesktopAccessibilityDiagnostics {
    @MainActor
    static func inspect() async -> String {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.antigravity").filter { !$0.isTerminated }
        guard apps.count == 1, let app = apps.first else { return "antigravity_instances=\(apps.count)" }
        let accessibility = DesktopAccessibility()
        let result = await accessibility.diagnosticSnapshot(pid: app.processIdentifier)
        return "accessibility_trusted=\(AXIsProcessTrusted()) \(result)"
    }

    @MainActor
    static func inspectChrome() async -> String {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").filter { !$0.isTerminated }
        guard apps.count == 1, let app = apps.first else { return "chrome_instances=\(apps.count)" }
        let accessibility = DesktopAccessibility()
        return await accessibility.diagnosticGoogleSnapshot(pid: app.processIdentifier)
    }

}

/// All accessibility traversal and presses are serialized off the main actor.
actor DesktopAccessibility {
    enum Step: Equatable {
        case inspect(allowSettings: Bool, allowAccount: Bool)
        case recover(DesktopLoginError)
        case signOut(expected: String)
        case waitForSignOut(allowConfirmation: Bool)
        case signIn(allowPress: Bool)
    }

    enum DesktopResult: Equatable {
        case waiting, unverifiedHub, treeFailure(AccessibilityTreeFailure)
        case signedOut, signedIn(String), ambiguousAccount, identityChanged
        case loginError(DesktopLoginError), pressedRecovery
        case pressedSignOut, pressedConfirmation, pressedSignIn, pressedSettings, pressedAccount, copyAvailable
    }
    enum BrowserResult { case waiting, needsUser(String), selectedAccount, confirmedDownload, continued(String) }

    private struct Node {
        let element: AXUIElement
        let parent: Int?
        let role: String
        let labels: [String]
        let url: String?
    }
    private struct DesktopOrigin {
        let bundlePath: String?
        let ports: Set<UInt16>
    }
    private enum BrowserTreeScope {
        case oauth(state: String, clientID: String)
        case googlePages
    }

    private let buttonRoles: Set<String> = ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXRadioButton", "AXTab"]
    private let accountLabels: Set<String> = ["account", "accounts", "account settings", "google account", "账号", "账户", "帐户", "帳號", "帳戶", "账号设置", "账户设置"]
    private let settingsLabels: Set<String> = ["settings", "open settings", "preferences", "设置", "偏好设置", "設定", "偏好設定"]
    private let signOutLabels: Set<String> = ["sign out", "sign out of google", "退出登录", "退出账户", "退出账号", "登出", "登出帳戶", "退出登入", "log out"]
    private let signInLabels: Set<String> = ["sign in", "sign in with google", "sign in to google", "continue with google", "使用 google 登录", "使用 google 登入", "使用 google 继续", "通过 google 继续", "用 google 继续", "继续使用 google", "使用 google 帐号继续", "使用 google 繼續", "透過 google 繼續", "登录", "登入"]
    private let copyLabels: Set<String> = ["copy sign-in link", "copy the sign-in link", "copy sign in link", "复制登录链接", "复制登入链接", "複製登入連結", "copy login link", "copy sign-in url", "复制登录网址"]
    private var origin = DesktopOrigin(bundlePath: nil, ports: [])
    private var desktopPID: pid_t?
    private var unverifiedHub = false
    private var treeFailure: AccessibilityTreeFailure?
    private var attributeReadError: AXError?

    func diagnosticSnapshot(pid: pid_t) -> String {
        let nodes = tree(pid: pid)
        guard !nodes.isEmpty else { return "result=\(String(describing: treeFailure))" }
        let areas = nodes.indices.filter { nodes[$0].role == "AXWebArea" }
        let trustedAreas = areas.filter { trustedWebArea(nodes[$0].url, origin: origin) }
        let settings = controls(nodes, labels: settingsLabels)
        let settingsTrusted = settings.filter { trustedDesktop($0, nodes) }
        let settingsContextual = settingsTrusted.filter { sidebarContext($0, nodes) }
        let accounts = accountNavigationCandidates(nodes)
        let signOuts = controls(nodes, labels: signOutLabels).filter { trustedDesktop($0, nodes) && accountScope($0, nodes) != nil }
        func pressable(_ indices: [Int]) -> Int {
            indices.filter { index in
                var actions: CFArray?
                return AXUIElementCopyActionNames(nodes[index].element, &actions) == .success
                    && ((actions as? [String])?.contains(kAXPressAction as String) ?? false)
            }.count
        }
        let recovery = recoveryScreen(nodes)?.error.rawValue ?? "none"
        let signed = NativeSignIn.signedByGoogle(pid: pid, bundle: "com.google.antigravity")
        return "login_error=\(recovery) desktop_signed=\(signed) nodes=\(nodes.count) missing_roles=\(nodes.filter { $0.role.isEmpty }.count) web_areas=\(areas.count) trusted_areas=\(trustedAreas.count) settings=\(settings.count) trusted_settings=\(settingsTrusted.count) sidebar_settings=\(settingsContextual.count) pressable_settings=\(pressable(settingsContextual)) account_buttons=\(accounts.count) pressable_accounts=\(pressable(accounts)) scoped_signouts=\(signOuts.count) pressable_signouts=\(pressable(signOuts)) read_error=\(attributeReadError.map { String($0.rawValue) } ?? "none")"
    }

    func diagnosticGoogleSnapshot(pid: pid_t) -> String {
        let nodes = tree(pid: pid, desktopOnly: false, browserScope: .googlePages)
        guard !nodes.isEmpty else { return "result=\(String(describing: treeFailure))" }
        let roleCounts = Dictionary(grouping: nodes, by: \.role).map { "\($0.key):\($0.value.count)" }.sorted().joined(separator: ",")
        let allWebAreas = nodes.filter { $0.role == "AXWebArea" }
        let areaDetails = allWebAreas.map { node in
            let parts = node.url.flatMap(URLComponents.init(string:))
            let host = parts?.host?.lowercased() ?? ""
            let category = host == "accounts.google.com" ? "google_accounts" : (host.hasSuffix(".google.com") ? "google_other" : (host.isEmpty ? "no_host" : "other"))
            return "scheme=\(parts?.scheme ?? "none") host=\(category)"
        }.joined(separator: ";")
        let areas = nodes.indices.filter { index in
            guard nodes[index].role == "AXWebArea", let url = nodes[index].url,
                  let parts = URLComponents(string: url) else { return false }
            return parts.scheme?.lowercased() == "https" && parts.host?.lowercased() == "accounts.google.com"
        }
        var summaries: [String] = []
        for area in areas {
            let members = descendants(area, nodes)
            let displayed = members.filter { visible(nodes[$0].element) }
            let labels = displayed.flatMap { nodes[$0].labels }.map(normalize)
            let appPhrase = labels.contains(where: GoogleChooserPolicy.identifiesAntigravity)
            let candidates = members.filter { index in
                buttonRoles.contains(nodes[index].role) && visible(nodes[index].element) && !emails(in: index, nodes: nodes).isEmpty
            }
            let roles = candidates.map { nodes[$0].role }.joined(separator: ",")
            let targetEmails = emails(in: area, nodes: nodes)
            let targetCandidates = candidates.filter { index in
                let found = emails(in: index, nodes: nodes)
                return targetEmails.count == 1 && found == targetEmails
            }
            let pressable = targetCandidates.filter { index in
                var actions: CFArray?
                return AXUIElementCopyActionNames(nodes[index].element, &actions) == .success
                    && ((actions as? [String])?.contains(kAXPressAction as String) ?? false)
            }
            let query = URLComponents(string: nodes[area].url ?? "")?.queryItems ?? []
            let names = Set(query.map(\.name))
            let state = query.first { $0.name == "state" }?.value
            let client = query.first { $0.name == "client_id" }?.value
            let bindingMatches = state.flatMap { state in client.map { GoogleOAuthBinding.matches(nodes[area].url ?? "", state: state, clientID: $0) } } ?? false
            let native = client.map { NativeSignIn.matchesURL(nodes[area].url ?? "", clientID: $0) } ?? false
            let nativeClient = client.map(NativeSignIn.knownClient) ?? false
            let headings = displayed.filter { nodes[$0].role == "AXHeading" }.flatMap { nodes[$0].labels }.map(normalize)
            let download = targetEmails.first.map { NativeSignIn.matchesContent(headings: headings, labels: labels, emails: targetEmails, target: $0) } ?? false
            let tab = windowAncestor(area, nodes).flatMap { singleTab(window: $0, nodes: nodes) } != nil
            summaries.append("native_path=\(native) desktop_client=\(nativeClient) download_prompt=\(download) single_tab=\(tab) headings=\(headings.count) area_members=\(members.count) app_phrase=\(appPhrase) visible_emails=\(targetEmails.count) email_control_roles=[\(roles)] target_controls=\(targetCandidates.count) pressable_targets=\(pressable.count) top_state=\(names.contains("state")) top_client=\(names.contains("client_id")) self_binding=\(bindingMatches)")
        }
        var scopeSummary = "scoped_test=unavailable"
        if areas.count == 1, let raw = nodes[areas[0]].url,
           let query = URLComponents(string: raw)?.queryItems,
           let state = query.first(where: { $0.name == "state" })?.value,
           let client = query.first(where: { $0.name == "client_id" })?.value {
            let scopedNodes = tree(pid: pid, desktopOnly: false, browserScope: .oauth(state: state, clientID: client))
            let scopedAreas = scopedNodes.filter { $0.role == "AXWebArea" && $0.url.map { GoogleOAuthBinding.matches($0, state: state, clientID: client) } == true }
            scopeSummary = "scoped_nodes=\(scopedNodes.count) scoped_areas=\(scopedAreas.count)"
        }
        let signed = NativeSignIn.signedByGoogle(pid: pid, bundle: "com.google.Chrome")
        return "chrome_signed=\(signed) nodes=\(nodes.count) all_web_areas=\(allWebAreas.count) area_details=[\(areaDetails)] google_areas=\(areas.count) read_error=\(attributeReadError.map { String($0.rawValue) } ?? "none") roles=[\(roleCounts)] \(scopeSummary) " + summaries.joined(separator: " | ")
    }


    private func recoveryScreen(_ nodes: [Node]) -> (button: Int, error: DesktopLoginError)? {
        let labels = DesktopLoginError.switchAccountLabels
        let retryLabels: Set<String> = ["重新登录", "重新登入", "sign in again"]
        let candidates = controls(nodes, labels: labels.union(retryLabels)).filter { trustedDesktop($0, nodes) }
        guard candidates.count == 1, let button = candidates.first else { return nil }
        for scope in boundedScopes(button, nodes) {
            let text = scope.filter { !nodes[$0].labels.isEmpty && visible(nodes[$0].element) }.flatMap { nodes[$0].labels }
            if let error = DesktopLoginError.detect(labels: text) {
                let retry = nodes[button].labels.contains { retryLabels.contains(normalize($0)) }
                if !retry || error == .verification { return (button, error) }
            }
        }
        return nil
    }

    func desktopStep(pid: pid_t, step: Step) -> DesktopResult {
        guard !Task.isCancelled else { return .waiting }
        let nodes = tree(pid: pid)
        func fallback() -> DesktopResult {
            if let error = attributeReadError { return .treeFailure(.readUnavailable(error.rawValue)) }
            return treeFailure.map(DesktopResult.treeFailure) ?? (unverifiedHub ? .unverifiedHub : .waiting)
        }
        guard !nodes.isEmpty else { return fallback() }
        let copies = controls(nodes, labels: copyLabels).filter { trustedDesktop($0, nodes) && hasSignInContext($0, nodes) }
        let signIns = controls(nodes, labels: signInLabels).filter { trustedDesktop($0, nodes) && hasSignInContext($0, nodes) }
        let signOuts = controls(nodes, labels: signOutLabels).filter { trustedDesktop($0, nodes) && accountScope($0, nodes) != nil }
        if attributeReadError != nil { return fallback() }

        let allSignOuts = controls(nodes, labels: signOutLabels).filter { trustedDesktop($0, nodes) }
        let loginVisible = copies.count == 1 || signIns.count == 1
        let account = signOuts.count == 1 ? accountScope(signOuts[0], nodes).map { emails(in: $0, nodes: nodes) } : nil
        if attributeReadError != nil { return fallback() }

        if allSignOuts.isEmpty, !loginVisible, let recovery = recoveryScreen(nodes) {
            guard attributeReadError == nil else { return fallback() }
            if case .recover(let expected) = step, recovery.error == expected {
                return press(recovery.button, nodes) ? .pressedRecovery : fallback()
            }
            return .loginError(recovery.error)
        }
        switch step {
        case .recover: return .identityChanged
        case let .inspect(allowSettings, allowAccount):
            if !allSignOuts.isEmpty {
                guard allSignOuts.count == 1, account?.count == 1, let email = account?.first,
                      copies.isEmpty && signIns.isEmpty else { return .ambiguousAccount }
                return .signedIn(email)
            }
            if loginVisible {
                let signedOut = (copies + signIns).contains { hasSignedOutContext($0, nodes) }
                guard attributeReadError == nil else { return fallback() }
                if signedOut || copies.count == 1 { return .signedOut }
                return fallback()
            }
            let result = navigateSettings(nodes, allowSettings: allowSettings, allowAccount: allowAccount)
            return result == .waiting ? fallback() : result

        case let .signOut(expected):
            // Re-read the account in the same snapshot used for the destructive action.
            guard allSignOuts.count == 1, signOuts.count == 1, copies.isEmpty, signIns.isEmpty,
                  account == [expected.lowercased()] else { return .identityChanged }
            if press(signOuts[0], nodes) { return .pressedSignOut }
            return fallback()
        case let .waitForSignOut(allowConfirmation):
            if allSignOuts.isEmpty && loginVisible { return .signedOut }
            if allowConfirmation {
                let confirmLabels = signOutLabels.union(["confirm", "yes", "确认", "确定", "是", "確認", "確定"])
                let confirmations = controls(nodes, labels: confirmLabels).filter { trustedDesktop($0, nodes) && inConfirmation($0, nodes) }
                if confirmations.count == 1 && press(confirmations[0], nodes) { return .pressedConfirmation }
            }
            return fallback()
        case let .signIn(allowPress):
            guard allSignOuts.isEmpty else { return .identityChanged }
            if copies.count == 1 { return .copyAvailable }
            if allowPress && signIns.count == 1 && press(signIns[0], nodes) { return .pressedSignIn }
            return fallback()
        }
    }

    func hasCopyLink(pid: pid_t) -> Bool {
        let nodes = tree(pid: pid)
        let copies = controls(nodes, labels: copyLabels).filter { trustedDesktop($0, nodes) && hasSignInContext($0, nodes) }
        return attributeReadError == nil && copies.count == 1
    }

    func pressCopyLink(pid: pid_t, expectedChangeCount: Int) async -> Bool {
        guard !Task.isCancelled else { return false }
        let nodes = tree(pid: pid)
        let candidates = controls(nodes, labels: copyLabels).filter { trustedDesktop($0, nodes) && hasSignInContext($0, nodes) }
        guard candidates.count == 1, await MainActor.run(body: { NSPasteboard.general.changeCount == expectedChangeCount }) else { return false }
        return press(candidates[0], nodes)
    }

    private var oldWindows: [AXUIElement] = []
    private var oldChromePID: pid_t?
    private var selectedWindow: AXUIElement?
    private var chooserTab: AXUIElement?
    private var chosenAt: TimeInterval?
    private var confirmedDownload = false
    private var needsManualVerification = false
    private var windowSnapshotValid = false

    private func singleTab(window: Int, nodes: [Node]) -> AXUIElement? {
        let tabs = descendants(window, nodes).filter { index in
            guard ["AXRadioButton", "AXTab"].contains(nodes[index].role) else { return false }
            var parent = nodes[index].parent
            while let p = parent {
                if nodes[p].role == "AXWebArea" { break }
                if nodes[p].role == "AXTabGroup" { return true }
                parent = nodes[p].parent
            }
            return false
        }
        guard tabs.count == 1 else { return nil }
        return nodes[tabs[0]].element
    }


    // Antigravity may have already sent this same request to the default browser.
    // Only operate inside the new Chrome window launched for the chosen profile.
    func prepareBrowser(pid: pid_t?) {
        oldChromePID = pid
        selectedWindow = nil
        chooserTab = nil
        chosenAt = nil
        confirmedDownload = false
        needsManualVerification = false
        windowSnapshotValid = pid == nil
        oldWindows = []
        guard let pid else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.35)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success {
            if let windows = value as? [AXUIElement] {
                oldWindows = windows
                windowSnapshotValid = true
            }
        }
    }

    func browserStep(pid: pid_t, email: String, link: AuthLink, confirmDownload: Bool,
                     allowAccount: Bool, allowContinue: Bool, previousPages: Set<String>) -> BrowserResult {
        let clientID = link.clientID
        guard !Task.isCancelled, let state = link.state, state.count >= 16 else {
            return .needsUser("无法核对本次 Google 登录会话，请在 Chrome 中手动选择账号。")
        }
        guard !needsManualVerification else {
            return .needsUser("请在 Chrome 中手动完成身份验证和后续授权，工具会继续核对桌面端账号。")
        }
        guard windowSnapshotValid, oldChromePID == nil || oldChromePID == pid else {
            return .needsUser("Chrome 窗口已变化，请在目标个人资料中手动继续。")
        }
        let nodes = tree(pid: pid, desktopOnly: false, browserScope: .oauth(state: state, clientID: clientID))
        if nodes.isEmpty && treeFailure == nil { return .waiting }
        guard !nodes.isEmpty, attributeReadError == nil else {
            return .needsUser("无法完整读取 Chrome 登录页面，请关闭无关窗口后重试，或手动选择账号。")
        }
        let areas = nodes.indices.filter { index in
            guard nodes[index].role == "AXWebArea", let value = nodes[index].url,
                  let url = URLComponents(string: value), url.scheme?.lowercased() == "https",
                  url.host?.lowercased() == "accounts.google.com", url.user == nil, url.password == nil,
                  url.port == nil || url.port == 443 else { return false }
            return matchesOAuthBinding(value, state: state, clientID: clientID)
                || (selectedWindow != nil && NativeSignIn.matchesURL(value, clientID: clientID))
        }
        guard areas.count == 1 else {
            if areas.isEmpty {
                if selectedWindow != nil, nodes.contains(where: { $0.role == "AXWebArea" && $0.url.map(GoogleOAuthBinding.isTrustedPage) == true }) {
                    chosenAt = nil
                    return .needsUser("Google 正在要求验证或进一步授权。请检查目标 Chrome 窗口，完成后会自动核对桌面账号。")
                }
                return .waiting
            }
            return .needsUser("发现多个匹配的登录页。请在新打开的 Chrome 窗口手动选择账号。")
        }
        let area = areas[0]
        guard let window = windowAncestor(area, nodes), !hasWebAreaAncestor(area, nodes) else { return .waiting }
        selectedWindow = nodes[window].element
        let members = descendants(area, nodes)
        let displayed = members.filter { visible(nodes[$0].element) }
        let text = displayed.flatMap { nodes[$0].labels }.map(normalize).joined(separator: " | ")
        guard attributeReadError == nil else { return .needsUser("Chrome 登录页面读取失败，请手动选择账号。") }
        guard !GoogleChooserPolicy.requiresHumanVerification([text]) else {
            chosenAt = nil
            needsManualVerification = true
            return .needsUser("Google 需要验证身份，请按页面提示手动完成。")
        }
        let pageLabels = displayed.flatMap { nodes[$0].labels }.map(normalize)
        guard pageLabels.contains(where: GoogleChooserPolicy.identifiesAntigravity) else {
            return .needsUser("无法确认登录页面对应 Antigravity，请核对后手动继续。")
        }
        guard emails(in: area, nodes: nodes).contains(where: { $0.caseInsensitiveCompare(email) == .orderedSame }), attributeReadError == nil else {
            return .needsUser("Google 页面中未找到目标邮箱，请核对 Chrome 个人资料并手动选择账号。")
        }

        if let raw = nodes[area].url, NativeSignIn.matchesURL(raw, clientID: clientID) {
            if confirmedDownload { return .waiting }
            guard confirmDownload else { return .needsUser("Google 要求确认应用来源。请核对后在 Chrome 中点“登录”。") }
            guard link.knownDesktopRequest, let chosenAt, ProcessInfo.processInfo.systemUptime - chosenAt <= 30,
                  let chooserTab, let tab = singleTab(window: window, nodes: nodes), CFEqual(tab, chooserTab) else {
                return .needsUser("来源确认页未能匹配刚才的账号选择、标签页或请求，请手动核对。")
            }
            let headings = displayed.filter { nodes[$0].role == "AXHeading" }.flatMap { nodes[$0].labels }.map(normalize)
            let buttons = controls(nodes, labels: ["登录", "登入", "sign in"]).filter { members.contains($0) && nodes[$0].role == "AXButton" }
            guard NativeSignIn.matchesContent(headings: headings, labels: pageLabels,
                                              emails: emails(in: area, nodes: nodes), target: email),
                  buttons.count == 1, attributeReadError == nil else {
                return .needsUser("来源确认页的标题、邮箱或按钮不匹配，请在 Chrome 中核对。")
            }
            guard let desktopPID, NativeSignIn.signedByGoogle(pid: desktopPID, bundle: "com.google.antigravity"),
                  NativeSignIn.signedByGoogle(pid: pid, bundle: "com.google.Chrome") else {
                return .needsUser("无法确认 Antigravity 或 Chrome 的 Google 签名，已停止自动确认。")
            }
            let current = attribute(nodes[area].element, kAXURLAttribute as String)
            guard ((current as? URL)?.absoluteString ?? (current as? String)) == raw,
                  !Task.isCancelled, attributeReadError == nil else { return .waiting }
            confirmedDownload = true
            if press(buttons[0], nodes, desktop: false) { return .confirmedDownload }
            return .needsUser("未确认“登录”按钮已响应，请查看 Google 登录页。")
        }

        if GoogleChooserPolicy.isChooser(pageLabels) {
            guard allowAccount else { return .waiting }
            let accounts = members.filter { index in
                buttonRoles.contains(nodes[index].role) && visible(nodes[index].element)
                    && isOnlyTarget(emails(in: index, nodes: nodes), email: email)
            }
            if accounts.count == 1 && browserAreaStillMatches(area, nodes, state: state, clientID: clientID)
                && press(accounts[0], nodes, desktop: false) {
                chooserTab = singleTab(window: window, nodes: nodes)
                chosenAt = ProcessInfo.processInfo.systemUptime
                return .selectedAccount
            }
            return .needsUser("无法唯一识别可点击的目标邮箱，请在 Chrome 中手动选择。")
        }
        // Only ordinary Antigravity sign-in scopes may be approved automatically.
        // Leave agreements and ambiguous accounts to the user, and never press
        // the same page twice while a prior submission is still processing.
        let agreementWords = ["agree to", "accept the terms", "i agree", "同意服务条款", "接受服务条款", "同意條款"]
        let pageEmails = emails(in: area, nodes: nodes)
        guard allowContinue, isOnlyTarget(pageEmails, email: email),
              !agreementWords.contains(where: text.contains) else {
            return .needsUser("请在 Chrome 中核对 Google 页面上的授权或验证提示并手动继续。")
        }
        let material = (nodes[area].url ?? "") + "\n" + text
        let signature = SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
        guard !previousPages.contains(signature) else { return .waiting }
        let continues = controls(nodes, labels: ["continue", "继续", "繼續", "allow", "允许", "允許"]).filter { members.contains($0) }
        if continues.count == 1 && browserAreaStillMatches(area, nodes, state: state, clientID: clientID)
            && press(continues[0], nodes, desktop: false) { return .continued(signature) }
        return .needsUser("无法唯一识别 Google 账号或继续按钮，请核对邮箱后手动操作。")
    }
    private func browserAreaStillMatches(_ index: Int, _ nodes: [Node], state: String, clientID: String) -> Bool {
        let raw = attribute(nodes[index].element, kAXURLAttribute as String)
        guard let value = (raw as? URL)?.absoluteString ?? (raw as? String), GoogleOAuthBinding.isTrustedPage(value) else { return false }
        return matchesOAuthBinding(value, state: state, clientID: clientID)
    }

    private func tree(pid: pid_t, desktopOnly: Bool = true, browserScope: BrowserTreeScope? = nil) -> [Node] {
        let diagnostic = CommandLine.arguments.contains("--diagnose-antigravity-ax") || CommandLine.arguments.contains("--diagnose-google-ax")
        let started = Date()
        var visited = 0
        var maxDepth = 0
        var remaining = 0
        var stopReason = "complete"
        defer {
            if diagnostic {
                let elapsed = Date().timeIntervalSince(started)
                let text = "ax_tree visited=\(visited) max_depth=\(maxDepth) remaining=\(remaining) reason=\(stopReason) elapsed=\(String(format: "%.2f", elapsed))s\n"
                FileHandle.standardError.write(Data(text.utf8))
            }
        }
        treeFailure = nil
        attributeReadError = nil
        if desktopOnly {
            desktopPID = pid
            origin = desktopOrigin(pid: pid)
            unverifiedHub = false
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.35)
        let activation = ElectronAccessibility.request { name, enabled in
            AXUIElementSetAttributeValue(app, name as CFString, enabled ? kCFBooleanTrue : kCFBooleanFalse)
        }
        var windowValue: CFTypeRef?
        let windowError = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowValue)
        guard windowError == .success, var windows = windowValue as? [AXUIElement] else {
            treeFailure = .windowsUnavailable(windowError.rawValue)
            return []
        }
        guard !windows.isEmpty else { treeFailure = .noWindows; return [] }
        if case .oauth = browserScope {
            if let selectedWindow {
                windows = windows.filter { CFEqual($0, selectedWindow) }
            } else if oldChromePID == pid {
                windows = windows.filter { window in !oldWindows.contains { CFEqual($0, window) } }
            }
            if windows.isEmpty { return [] }
        }
        var nodes: [Node] = []
        var pending: [(AXUIElement, Int?, Int)] = windows.map { ($0, nil, 0) }.reversed()
        let deadline = Date().addingTimeInterval(6)
        while !Task.isCancelled, Date() < deadline, nodes.count < 1_800, let (element, parent, depth) = pending.popLast() {
            visited += 1
            maxDepth = max(maxDepth, depth)
            AXUIElementSetMessagingTimeout(element, 0.35)
            let role = string(element, kAXRoleAttribute as String) ?? ""
            guard !role.isEmpty else {
                stopReason = "missing_role"
                treeFailure = .readUnavailable((attributeReadError ?? .noValue).rawValue)
                return []
            }
            let labels = ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) ? [] : [string(element, kAXTitleAttribute as String),
                          string(element, kAXDescriptionAttribute as String),
                          string(element, kAXValueAttribute as String)].compactMap { $0 }.filter { !$0.isEmpty && $0.count < 2_000 }
            let urlValue = role == "AXWebArea" ? attribute(element, kAXURLAttribute as String) : nil
            let url = (urlValue as? URL)?.absoluteString ?? (urlValue as? String)
            let index = nodes.count
            nodes.append(Node(element: element, parent: parent, role: role, labels: labels, url: url))
            if let error = attributeReadError {
                stopReason = "attribute_error"
                treeFailure = .readUnavailable(error.rawValue)
                return []
            }
            if desktopOnly && role == "AXWebArea" && !trustedWebArea(url, origin: origin) {
                if url == nil || url == "" { unverifiedHub = true }
                if let value = url, let parts = URLComponents(string: value),
                   parts.scheme?.lowercased() == "https", parts.host == "127.0.0.1" { unverifiedHub = true }
                continue
            }
            if !desktopOnly && role == "AXWebArea", let browserScope = browserScope {
                guard let value = url, GoogleOAuthBinding.isTrustedPage(value) else { continue }
                if case let .oauth(state, clientID) = browserScope,
                   !matchesOAuthBinding(value, state: state, clientID: clientID),
                   !(selectedWindow != nil && NativeSignIn.matchesURL(value, clientID: clientID)) { continue }
            }
            let childrenValue = attribute(element, kAXChildrenAttribute as String)
            if let childrenValue = childrenValue {
                guard let children = childrenValue as? [AXUIElement] else {
                    stopReason = "invalid_children"
                    treeFailure = .readUnavailable(AXError.illegalArgument.rawValue)
                    return []
                }
                // A truncated tree cannot establish that a control is unique.
                if depth >= 128 && !children.isEmpty {
                    remaining = pending.count + children.count
                    stopReason = "depth_limit"
                    treeFailure = .incomplete
                    return []
                }
                for child in children.reversed() { pending.append((child, index, depth + 1)) }
            }
            if let error = attributeReadError {
                stopReason = "children_error"
                treeFailure = .readUnavailable(error.rawValue)
                return []
            }
        }
        guard pending.isEmpty && !Task.isCancelled else {
            remaining = pending.count
            stopReason = Date() >= deadline ? "deadline" : (nodes.count >= 1_800 ? "node_limit" : "cancelled")
            if !Task.isCancelled { treeFailure = .incomplete }
            return []
        }
        if desktopOnly {
            treeFailure = ElectronAccessibility.failure(activation: activation, hasWebArea: nodes.contains { $0.role == "AXWebArea" })
        }
        return nodes
    }

    private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, key as CFString, &result)
        if AccessibilityAttributePolicy.isUncertain(error) && attributeReadError == nil {
            attributeReadError = error
        }
        return error == .success ? result : nil
    }
    private func string(_ element: AXUIElement, _ key: String) -> String? { attribute(element, key) as? String }
    private func processPath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard length > 0, Int(length) < buffer.count else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
    private func processIdentity(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let length = withUnsafeMutablePointer(to: &info) {
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0, Int32(MemoryLayout<proc_bsdinfo>.size))
        }
        return length == MemoryLayout<proc_bsdinfo>.size ? info : nil
    }
    private func desktopOrigin(pid: pid_t) -> DesktopOrigin {
        guard let executable = processPath(pid) else { return DesktopOrigin(bundlePath: nil, ports: []) }
        let mainURL = URL(fileURLWithPath: executable).resolvingSymlinksInPath()
        let macOS = mainURL.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        let bundle = contents.deletingLastPathComponent()
        guard mainURL.lastPathComponent == "Antigravity", macOS.lastPathComponent == "MacOS",
              contents.lastPathComponent == "Contents", bundle.pathExtension == "app" else {
            return DesktopOrigin(bundlePath: nil, ports: [])
        }
        let root = bundle.path
        let expectedServer = contents.appendingPathComponent("Resources/bin/language_server").resolvingSymlinksInPath().path
        guard expectedServer.hasPrefix(root + "/Contents/") else { return DesktopOrigin(bundlePath: root, ports: []) }
        var children = [pid_t](repeating: 0, count: 1_024)
        let count = children.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        guard count > 0, count < children.count else { return DesktopOrigin(bundlePath: root, ports: []) }
        var ports = Set<UInt16>()
        for child in children.prefix(Int(count)) where child > 0 {
            guard let before = processIdentity(child), before.pbi_ppid == UInt32(pid), before.pbi_pid == UInt32(child),
                  let path = processPath(child), URL(fileURLWithPath: path).resolvingSymlinksInPath().path == expectedServer else { continue }
            let required = proc_pidinfo(child, PROC_PIDLISTFDS, 0, nil, 0)
            guard required > 0, required <= 256 * 1024 else { continue }
            let capacity = Int(required) / MemoryLayout<proc_fdinfo>.stride + 64
            var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
            let bytes = descriptors.withUnsafeMutableBytes { proc_pidinfo(child, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
            guard bytes > 0, Int(bytes) < capacity * MemoryLayout<proc_fdinfo>.stride else { continue }
            var found = Set<UInt16>()
            for fd in descriptors.prefix(Int(bytes) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
                var socket = socket_fdinfo()
                let size = withUnsafeMutablePointer(to: &socket) {
                    proc_pidfdinfo(child, fd.proc_fd, PROC_PIDFDSOCKETINFO, $0, Int32(MemoryLayout<socket_fdinfo>.size))
                }
                guard size == MemoryLayout<socket_fdinfo>.size, socket.psi.soi_family == AF_INET,
                      socket.psi.soi_type == SOCK_STREAM, socket.psi.soi_protocol == IPPROTO_TCP,
                      socket.psi.soi_kind == SOCKINFO_TCP, Int32(socket.psi.soi_options) & SO_REUSEPORT == 0 else { continue }
                let tcp = socket.psi.soi_proto.pri_tcp
                guard tcp.tcpsi_state == TSI_S_LISTEN,
                      tcp.tcpsi_ini.insi_laddr.ina_46.i46a_addr4.s_addr == inet_addr("127.0.0.1") else { continue }
                let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport))
                if port != 0 { found.insert(port) }
            }
            // Refuse results if the PID was replaced or reparented during inspection.
            guard let after = processIdentity(child), after.pbi_ppid == before.pbi_ppid,
                  after.pbi_start_tvsec == before.pbi_start_tvsec, after.pbi_start_tvusec == before.pbi_start_tvusec,
                  processPath(child).map({ URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }) == expectedServer else { continue }
            ports.formUnion(found)
        }
        return DesktopOrigin(bundlePath: root, ports: ports)
    }
    private func normalize(_ string: String) -> String {
        string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    private func controls(_ nodes: [Node], labels: Set<String>) -> [Int] {
        nodes.indices.filter { index in
            buttonRoles.contains(nodes[index].role) && nodes[index].labels.contains { labels.contains(normalize($0)) }
                && visible(nodes[index].element, requiredForCandidate: true)
        }
    }
    private func descendants(_ root: Int, _ nodes: [Node]) -> [Int] {
        var result = [root]
        var i = root + 1
        while i < nodes.count {
            var p = nodes[i].parent
            var inside = false
            while let current = p {
                if current == root { inside = true; break }
                p = nodes[current].parent
            }
            if !inside { break }
            result.append(i)
            i += 1
        }
        return result
    }
    private func boundedScopes(_ index: Int, _ nodes: [Node]) -> [[Int]] {
        var scopes: [[Int]] = []
        var parent = nodes[index].parent
        while let current = parent {
            if ["AXWindow", "AXWebArea", "AXApplication"].contains(nodes[current].role) { break }
            let members = descendants(current, nodes)
            if members.count > 160 { break }
            scopes.append(members)
            parent = nodes[current].parent
        }
        return scopes
    }
    private func trustedDesktop(_ index: Int, _ nodes: [Node], fresh: DesktopOrigin? = nil) -> Bool {
        // A nested web area can be an arbitrary in-app browser page, even when
        // its parent is the Hub. Only a unique top-level app-owned area is used.
        let checkedOrigin = fresh ?? origin
        var parent: Int? = index
        var webArea: Int?
        while let current = parent {
            if nodes[current].role == "AXWebArea" {
                if webArea != nil { return false }
                webArea = current
                let actual: String?
                if fresh != nil {
                    let value = attribute(nodes[current].element, kAXURLAttribute as String)
                    actual = (value as? URL)?.absoluteString ?? (value as? String)
                } else { actual = nodes[current].url }
                guard trustedWebArea(actual, origin: checkedOrigin) else { return false }
            }
            parent = nodes[current].parent
        }
        if let area = webArea {
            guard let window = windowAncestor(area, nodes) else { return false }
            let matching = nodes.indices.filter { candidate in
                nodes[candidate].role == "AXWebArea" && windowAncestor(candidate, nodes) == window
                    && trustedWebArea(nodes[candidate].url, origin: checkedOrigin)
                    && !hasWebAreaAncestor(candidate, nodes)
            }
            if matching.count != 1 || matching.first != area { return false }
        }
        return webArea != nil || !unverifiedHub
    }
    private func trustedWebArea(_ value: String?, origin: DesktopOrigin) -> Bool {
        DesktopOriginPolicy.trusts(value, bundlePath: origin.bundlePath, ports: origin.ports)
    }
    private func hasWebAreaAncestor(_ index: Int, _ nodes: [Node]) -> Bool {
        var parent = nodes[index].parent
        while let current = parent {
            if nodes[current].role == "AXWebArea" { return true }
            parent = nodes[current].parent
        }
        return false
    }
    private func windowAncestor(_ index: Int, _ nodes: [Node]) -> Int? {
        var parent: Int? = index
        while let current = parent {
            if nodes[current].role == "AXWindow" { return current }
            parent = nodes[current].parent
        }
        return nil
    }
    private func navigateSettings(_ nodes: [Node], allowSettings: Bool, allowAccount: Bool) -> DesktopResult {
        let accounts = accountNavigationCandidates(nodes)
        if !accounts.isEmpty {
            if allowAccount && accounts.count == 1 && press(accounts[0], nodes) { return .pressedAccount }
            return .waiting
        }
        guard allowSettings else { return .waiting }
        let settings = controls(nodes, labels: settingsLabels).filter {
            trustedDesktop($0, nodes) && sidebarContext($0, nodes)
        }
        if settings.count == 1 && press(settings[0], nodes) { return .pressedSettings }
        return .waiting
    }
    private func accountNavigationCandidates(_ nodes: [Node]) -> [Int] {
        var accounts = Set(controls(nodes, labels: accountLabels).filter {
            trustedDesktop($0, nodes) && settingsContext($0, nodes)
        })
        for index in nodes.indices where nodes[index].role == "AXButton" && nodes[index].labels.contains(where: { $0.contains("@") }) {
            guard visible(nodes[index].element, requiredForCandidate: true), trustedDesktop(index, nodes), profileSettingsContext(index, nodes),
                  AccountNavigationPolicy.isProfileButton(role: nodes[index].role, labels: nodes[index].labels,
                                                          emailCount: emails(in: index, nodes: nodes).count) else { continue }
            accounts.insert(index)
        }
        return accounts.sorted()
    }
    private func profileSettingsContext(_ index: Int, _ nodes: [Node]) -> Bool {
        let categories: Set<String> = ["general", "appearance", "models", "常规", "通用", "外观", "模型", "一般", "外觀"]
        return boundedScopes(index, nodes).contains { members in
            let labels = members.filter { nodes[$0].role == "AXButton" && visible(nodes[$0].element) }
                .flatMap { nodes[$0].labels }.map(normalize)
            return Set(labels.filter { categories.contains($0) }).count >= 2
        }
    }
    private func settingsContext(_ index: Int, _ nodes: [Node]) -> Bool {
        let categories: Set<String> = ["general", "appearance", "models", "privacy", "network", "常规", "通用", "外观", "模型", "隐私", "网络", "一般", "外觀", "隱私", "網路"]
        return boundedScopes(index, nodes).contains { members in
            let labels = members.filter { visible(nodes[$0].element) }.flatMap { nodes[$0].labels }.map(normalize)
            return labels.contains { settingsLabels.contains($0) || categories.contains($0) }
        } || ancestorHasLabel(index, nodes, labels: settingsLabels, roles: ["AXWindow"])
    }
    private func sidebarContext(_ index: Int, _ nodes: [Node]) -> Bool {
        let sidebar: Set<String> = ["sidebar", "navigation", "main navigation", "侧边栏", "导航", "側邊欄", "導覽"]
        if ancestorHasLabel(index, nodes, labels: sidebar, roles: nil) { return true }
        let peers: Set<String> = ["new conversation", "new chat", "new session", "新建会话", "新建对话", "新建聊天", "新增對話"]
        if boundedScopes(index, nodes).contains(where: { members in
            members.contains { member in visible(nodes[member].element) && nodes[member].labels.contains { peers.contains(normalize($0)) } }
        }) { return true }
        // A uniquely named native Settings button is itself app chrome.
        var parent = nodes[index].parent
        while let current = parent {
            if nodes[current].role == "AXWebArea" { return false }
            parent = nodes[current].parent
        }
        return true
    }
    private func ancestorHasLabel(_ index: Int, _ nodes: [Node], labels: Set<String>, roles: Set<String>?) -> Bool {
        var parent = nodes[index].parent
        while let current = parent {
            if (roles == nil || roles!.contains(nodes[current].role)),
               nodes[current].labels.contains(where: { labels.contains(normalize($0)) }) { return true }
            parent = nodes[current].parent
        }
        return false
    }
    private func accountScope(_ index: Int, _ nodes: [Node]) -> [Int]? {
        boundedScopes(index, nodes).first { members in
            members.contains { node in visible(nodes[node].element) && nodes[node].labels.contains { accountLabels.contains(normalize($0)) } }
                && !emails(in: members, nodes: nodes).isEmpty
        }
    }
    private func hasSignInContext(_ index: Int, _ nodes: [Node]) -> Bool {
        boundedScopes(index, nodes).contains { members in
            let labels = members.filter { visible(nodes[$0].element) }.flatMap { nodes[$0].labels }.map(normalize)
            return labels.contains { accountLabels.contains($0) || $0.contains("antigravity") }
                && labels.contains { $0.contains("sign in") || $0.contains("sign-in") || $0.contains("登录") || $0.contains("登入") || $0.contains("continue with google") || (($0.contains("继续") || $0.contains("繼續")) && $0.contains("google")) }
        }
    }
    private func hasSignedOutContext(_ index: Int, _ nodes: [Node]) -> Bool {
        boundedScopes(index, nodes).contains { members in
            let labels = members.filter { visible(nodes[$0].element) }.flatMap { nodes[$0].labels }.map(normalize)
            let signedOut: Set<String> = ["welcome to antigravity!", "welcome to antigravity", "欢迎使用 antigravity", "signed out", "not signed in", "you are signed out", "you are not signed in", "sign in to antigravity", "sign in to google antigravity", "未登录", "尚未登录", "已退出登录", "登录 antigravity"]
            return labels.contains { signedOut.contains($0) }
                && !labels.contains { ["add account", "add another account", "添加账号", "添加账户"].contains($0) }
        }
    }
    private func matchesOAuthBinding(_ raw: String, state: String, clientID: String) -> Bool {
        GoogleOAuthBinding.matches(raw, state: state, clientID: clientID)
    }
    private func inConfirmation(_ index: Int, _ nodes: [Node]) -> Bool {
        var parent = nodes[index].parent
        while let current = parent {
            if ["AXSheet", "AXDialog", "AXAlert"].contains(nodes[current].role) {
                let text = descendants(current, nodes).flatMap { nodes[$0].labels }.map(normalize).joined(separator: " ")
                return (text.contains("sign out") || text.contains("退出登录"))
                    && !["delete", "remove account", "删除"].contains(where: text.contains)
            }
            if nodes[current].role == "AXWindow" { break }
            parent = nodes[current].parent
        }
        return false
    }
    private func emails(in root: Int, nodes: [Node]) -> Set<String> { emails(in: descendants(root, nodes), nodes: nodes) }
    private func isOnlyTarget(_ identities: Set<String>, email: String) -> Bool {
        identities.count == 1 && identities.first?.caseInsensitiveCompare(email) == .orderedSame
    }
    private func emails(in members: [Int], nodes: [Node]) -> Set<String> {
        let pattern = #"[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var result = Set<String>()
        for index in members where visible(nodes[index].element) {
            for label in nodes[index].labels {
                let range = NSRange(label.startIndex..<label.endIndex, in: label)
                for match in regex.matches(in: label, range: range) {
                    if let r = Range(match.range, in: label) { result.insert(String(label[r]).lowercased()) }
                }
            }
        }
        return result
    }
    private func visible(_ element: AXUIElement, requiredForCandidate: Bool = false) -> Bool {
        if let enabled = attribute(element, kAXEnabledAttribute as String) as? Bool, !enabled { return false }
        if let hidden = attribute(element, "AXHidden") as? Bool, hidden { return false }
        guard let value = attribute(element, kAXSizeAttribute as String), CFGetTypeID(value) == AXValueGetTypeID() else {
            if requiredForCandidate && attributeReadError == nil { attributeReadError = .noValue }
            return false
        }
        let axValue = value as! AXValue
        var size = CGSize.zero
        guard AXValueGetValue(axValue, .cgSize, &size) else {
            if requiredForCandidate && attributeReadError == nil { attributeReadError = .illegalArgument }
            return false
        }
        return size.width > 0 && size.height > 0
    }
    private func press(_ index: Int, _ nodes: [Node], desktop: Bool = true) -> Bool {
        guard !Task.isCancelled, attributeReadError == nil, visible(nodes[index].element), attributeReadError == nil else { return false }
        if desktop {
            guard let pid = desktopPID, trustedDesktop(index, nodes, fresh: desktopOrigin(pid: pid)), attributeReadError == nil else { return false }
        }
        var actions: CFArray?
        guard AXUIElementCopyActionNames(nodes[index].element, &actions) == .success,
              let names = actions as? [String], names.contains(kAXPressAction as String) else { return false }
        guard !Task.isCancelled else { return false }
        return AXUIElementPerformAction(nodes[index].element, kAXPressAction as CFString) == .success
    }
}
