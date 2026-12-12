import Foundation
import AppKit
import ApplicationServices

enum ChromeLaunchPolicy {
    static func validProfile(_ name: String) -> Bool {
        !name.isEmpty && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
            && !name.hasPrefix(".")
            && !["guest profile", "system profile"].contains(name.lowercased())
            && !name.contains("/") && !name.contains("\\")
            && name.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    static func arguments(profile: String, url: URL) -> [String] {
        ["--profile-directory=\(profile)", url.absoluteString]
    }
}

enum CopiedLinkPolicy {
    static func shouldRestore(before: Int, copied: Int, current: Int,
                              copiedValue: String?, currentValue: String?) -> Bool {
        copied == before + 1 && current == copied && copiedValue == currentValue
    }
}

/// NSWorkspace may complete after the timeout; resume the task only once.
final class OneShotResult: @unchecked Sendable {
    private let lock = NSLock()
    private var callback: ((Bool) -> Void)?

    init(_ callback: @escaping (Bool) -> Void) { self.callback = callback }
    func resolve(_ value: Bool) {
        lock.lock()
        let callback = self.callback
        self.callback = nil
        lock.unlock()
        callback?(value)
    }
}

/// Time spent in an automatic step is bounded independently of the longer
/// interval in which the user may complete an interactive Google challenge.
struct SwitchProgress {
    private(set) var lastAdvance: TimeInterval
    static let automaticTimeout: TimeInterval = 25

    init(now: TimeInterval) { lastAdvance = now }
    mutating func advance(now: TimeInterval) { lastAdvance = now }
    func stalled(now: TimeInterval) -> Bool { now - lastAdvance >= Self.automaticTimeout }
}

enum AccessibilityTreeFailure: Equatable {
    case noWindows
    case windowsUnavailable(Int32)
    case electronUnavailable(Int32)
    case readUnavailable(Int32)
    case incomplete

    var message: String {
        switch self {
        case .noWindows:
            return "未找到 Antigravity 窗口。请打开或恢复主窗口后重试。"
        case let .windowsUnavailable(code):
            return "无法读取 Antigravity 的辅助功能窗口（错误 \(code)）。请检查辅助功能权限并重试。"
        case let .electronUnavailable(code):
            return "Antigravity 未提供可用的 Electron 辅助功能界面（错误 \(code)）。请检查辅助功能权限或手动操作。"
        case let .readUnavailable(code):
            return "读取辅助功能界面失败（错误 \(code)），为避免误操作已暂停，请重试。"
        case .incomplete:
            return "Antigravity 的辅助功能界面过大或响应超时，无法安全识别唯一控件。请关闭无关窗口后重试。"
        }
    }
}

enum DesktopOriginPolicy {
    static func trusts(_ value: String?, bundlePath: String?, ports: Set<UInt16>) -> Bool {
        guard let value, let parts = URLComponents(string: value), parts.user == nil, parts.password == nil else { return false }
        if parts.scheme?.lowercased() == "https", parts.host == "127.0.0.1", let port = parts.port,
           (1...65535).contains(port) { return ports.contains(UInt16(port)) }
        if parts.scheme?.lowercased() == "file", parts.host == nil || parts.host == "", let root = bundlePath {
            let path = URL(fileURLWithPath: parts.path).resolvingSymlinksInPath().path
            return path.hasPrefix(root + "/Contents/")
        }
        return false
    }
}

/// Electron may not expose its Chromium tree until an assistive client asks.
/// A failure is advisory: an already-enabled tree can still be usable.
enum ElectronAccessibility {
    static let attribute = "AXManualAccessibility"

    static func request(_ set: (String, Bool) -> AXError) -> AXError {
        set(attribute, true)
    }

    static func failure(activation: AXError, hasWebArea: Bool) -> AccessibilityTreeFailure? {
        activation != .success && !hasWebArea ? .electronUnavailable(activation.rawValue) : nil
    }
}

/// Only a fresh, unmodified Google OAuth authorization URL copied from the app is accepted.
struct AuthLink {
    let url: URL
    let state: String?
    let clientID: String
    let routineConsentAllowed: Bool
    let knownDesktopRequest: Bool

    init?(_ clipboard: String) {
        let original = clipboard.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }),
              let components = URLComponents(string: original), components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "accounts.google.com", components.user == nil,
              components.password == nil, components.port == nil || components.port == 443,
              ["/o/oauth2/auth", "/o/oauth2/v2/auth"].contains(components.path),
              let url = URL(string: original) else { return nil }
        guard components.fragment == nil else { return nil }
        var form = components
        form.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        let items = form.queryItems ?? []
        func uniqueValue(_ key: String) -> String? {
            let matches = items.filter { $0.name == key }
            guard matches.count == 1, let value = matches[0].value, !value.isEmpty else { return nil }
            return value
        }
        for name in ["client_id", "response_type", "redirect_uri", "state", "scope", "code_challenge", "code_challenge_method"] {
            guard items.filter({ $0.name == name }).count <= 1 else { return nil }
        }
        guard let clientID = uniqueValue("client_id"), clientID.hasSuffix(".apps.googleusercontent.com"),
              uniqueValue("response_type") == "code", let redirect = uniqueValue("redirect_uri"),
              let destination = URLComponents(string: redirect), destination.user == nil, destination.password == nil,
              let host = destination.host?.lowercased(),
              (destination.scheme?.lowercased() == "https" && host == "antigravity.google" && (destination.port == nil || destination.port == 443)) ||
              (destination.scheme?.lowercased() == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)) else { return nil }
        self.url = url
        self.clientID = clientID
        self.state = uniqueValue("state")
        let knownScopes: Set<String> = [
            "openid", "email", "profile",
            "https://www.googleapis.com/auth/userinfo.email",
            "https://www.googleapis.com/auth/userinfo.profile",
            "https://www.googleapis.com/auth/aicode"
        ]
        let requestedScopes = Set((uniqueValue("scope") ?? "").split(whereSeparator: \.isWhitespace).map(String.init))
        self.knownDesktopRequest = NativeSignIn.knownClient(clientID)
            && NativeSignIn.matchesRequest(scopes: requestedScopes, destination: destination,
                                           challenge: uniqueValue("code_challenge"), method: uniqueValue("code_challenge_method"))
        self.routineConsentAllowed = requestedScopes.contains("https://www.googleapis.com/auth/aicode") && requestedScopes.isSubset(of: knownScopes)
    }
}

enum AccountNavigationPolicy {
    static func isProfileButton(role: String, labels: [String], emailCount: Int) -> Bool {
        guard role == "AXButton", emailCount == 1, labels.contains(where: { $0.contains("@") }) else { return false }
        let label = labels.joined(separator: " ").lowercased()
        let actions = ["delete", "remove", "sign out", "log out", "退出", "登出", "删除", "刪除", "移除"]
        return !actions.contains(where: label.contains)
    }
}

enum AccessibilityAttributePolicy {
    static func isUncertain(_ error: AXError) -> Bool {
        error != .success && error != .noValue && error != .attributeUnsupported
    }
}

enum GoogleOAuthBinding {
    static func isTrustedPage(_ raw: String) -> Bool {
        guard let parts = URLComponents(string: raw), parts.scheme?.lowercased() == "https",
              parts.host?.lowercased() == "accounts.google.com", parts.user == nil,
              parts.password == nil, parts.port == nil || parts.port == 443 else { return false }
        return true
    }

    static func matches(_ raw: String, state: String, clientID: String) -> Bool {
        guard state.count >= 16, !clientID.isEmpty, isTrustedPage(raw) else { return false }
        var queue: [(String, Bool, Bool)] = [(raw, false, false)]
        var checked = 0
        while !queue.isEmpty && checked < 64 {
            let (value, inheritedState, inheritedClient) = queue.removeFirst()
            checked += 1
            guard isTrustedPage(value), let parts = URLComponents(string: value) else { continue }
            let items = parts.queryItems ?? []
            let states = items.filter { $0.name == "state" }
            let clients = items.filter { $0.name == "client_id" }
            guard states.count <= 1, clients.count <= 1,
                  states.isEmpty || states[0].value == state,
                  clients.isEmpty || clients[0].value == clientID else { continue }
            let foundState = inheritedState || !states.isEmpty
            let foundClient = inheritedClient || !clients.isEmpty
            if foundState && foundClient { return true }
            for item in items {
                guard let nested = item.value, nested.contains("?"), queue.count < 64 else { continue }
                let next: String
                if nested.hasPrefix("/") && !nested.hasPrefix("//"),
                   let absolute = URL(string: nested, relativeTo: URL(string: "https://accounts.google.com")!)?.absoluteURL.absoluteString {
                    next = absolute
                } else { next = nested }
                if isTrustedPage(next) { queue.append((next, foundState, foundClient)) }
            }
        }
        return false
    }
}

enum GoogleChooserPolicy {
    static func identifiesAntigravity(_ label: String) -> Bool {
        let normalized = label.lowercased().filter { !$0.isWhitespace }
        let phrases: Set<String> = [
            "googleantigravity", "antigravity", "continuetoantigravity", "signintoantigravity",
            "continuetogoogleantigravity", "signintogoogleantigravity", "tocontinuetogoogleantigravity",
            "chooseanaccounttocontinuetogoogleantigravity", "继续前往googleantigravity", "继续使用googleantigravity",
            "繼續前往googleantigravity", "繼續使用googleantigravity",
            "继续前往antigravity", "繼續前往antigravity", "登录googleantigravity", "登入googleantigravity",
            "选择账号继续前往googleantigravity", "选择帐号继续前往googleantigravity", "tocontinuetoantigravity"
        ]
        return phrases.contains(normalized)
    }

    static func isChooser(_ labels: [String]) -> Bool {
        let phrases: Set<String> = ["chooseanaccount", "selectanaccount", "选择账号", "选择帐号", "选择账户", "選擇帳戶", "選擇帳號",
                                    "chooseanaccounttocontinuetogoogleantigravity", "选择账号继续前往googleantigravity"]
        return labels.contains { phrases.contains($0.lowercased().filter { !$0.isWhitespace }) }
    }

    static func requiresHumanVerification(_ labels: [String]) -> Bool {
        let text = labels.joined(separator: " ").lowercased()
        let markers = ["2-step", "two-step", "2 step", "verify it’s you", "verify it's you", "verify your identity",
                       "captcha", "robot", "password", "passkey", "security key", "verification code",
                       "验证码", "密碼", "密码", "通行密钥", "通行金鑰", "安全密钥", "安全金鑰", "两步验证",
                       "兩步驗證", "验证您的身份", "驗證您的身分", "确认您的身份", "確認您的身分", "验证身份", "機器人", "机器人"]
        return markers.contains(where: text.contains)
    }
}


enum DesktopLoginError: String, Equatable {
    case location, ineligible, expired, setup, verification

    static let switchAccountLabels: Set<String> = [
        "切换其他账号继续", "切换其他帐号继续", "切换其他账户继续", "切換其他帳戶繼續",
        "使用其他账号继续", "使用其他帐号继续", "使用其他账户继续", "switch accounts to continue",
        "switch account to continue", "use another account", "continue with different account",
        "continue with a different account"
    ]

    static func detect(labels: [String]) -> Self? {
        let text = labels.joined(separator: " ").lowercased()
        func has(_ phrases: String...) -> Bool { phrases.contains(where: text.contains) }
        // The generic setup/ineligibility heading may precede the actual cause.
        if has("not currently available in your location", "所在的地区暂不支持", "所在位置暂不可用", "所在地区不可用") {
            return .location
        }
        if has("please verify your account, then sign in again", "further action is required to use antigravity",
               "请验证您的账号") { return .verification }
        if has("context deadline exceeded", "登录超时") { return .expired }
        if has("ineligible to use antigravity", "not eligible for antigravity", "不符合使用条件") { return .ineligible }
        if has("unexpected issue setting up your account", "设置账号时出现意外") { return .setup }
        return nil
    }

    var message: String {
        switch self {
        case .verification: return "Antigravity 要求本人验证账号。请在桌面端完成验证后重新登录，或选择其他账号。"
        case .location: return "Antigravity 提示该账号在当前所在位置不可用。未完成登录，可选择其他可用账号。"
        case .ineligible: return "Antigravity 提示该账号暂不符合使用条件。请查看桌面端说明或选择其他账号。"
        case .expired: return "桌面端登录请求已超时。请重新选择账号以获取新链接。"
        case .setup: return "Antigravity 未能完成账号设置。请查看桌面端错误信息。"
        }
    }
}
