import Foundation

/// Only the initial, explicitly requested switch may enter signOut.
/// Inspecting an account, resuming after login, and verifying can never sign out.
struct SwitchFlow {
    enum Phase: Equatable {
        case inspect, recover(DesktopLoginError), signOut(String), confirm, signIn, copy, verify
        var title: String {
            switch self {
            case .inspect: return "核对当前账号"
            case .recover: return "返回登录页"
            case .signOut, .confirm: return "退出原账号"
            case .signIn, .copy: return "获取登录链接"
            case .verify: return "Google 登录与桌面核验"
            }
        }
        var stage: Int {
            switch self {
            case .inspect, .recover: return 1
            case .signOut, .confirm: return 2
            case .signIn, .copy: return 3
            case .verify: return 4
            }
        }
        var interactive: Bool { self == .verify || self == .copy }
    }

    enum Effect: Equatable {
        case idle, progress(String), blocked(String), failed(String)
        case checked(String?), alreadyCurrent(String), verified(String), mismatch(String)
    }

    let target: String?
    private(set) var phase: Phase = .inspect
    private(set) var observedEmail: String?
    private var settingsPressed = false
    private var accountPressed = false
    private var confirmationPressed = false
    private var signInPressed = false
    private var mismatchCandidate: String?
    private var recoveringFrom: DesktopLoginError?

    var step: DesktopAccessibility.Step {
        switch phase {
        case .inspect, .copy, .verify:
            return .inspect(allowSettings: !settingsPressed, allowAccount: !accountPressed)
        case .recover(let error): return .recover(error)
        case .signOut(let expected): return .signOut(expected: expected)
        case .confirm: return .waitForSignOut(allowConfirmation: !confirmationPressed)
        case .signIn: return .signIn(allowPress: !signInPressed)
        }
    }

    mutating func resetNavigation() {
        settingsPressed = false
        accountPressed = false
    }

    mutating func browserOpened() {
        guard phase == .copy else { return }
        phase = .verify
        resetNavigation()
    }

    mutating func accept(_ result: DesktopAccessibility.DesktopResult) -> Effect {
        if case .signedIn = result {} else { mismatchCandidate = nil }
        switch result {
        case let .loginError(error):
            // The previous error page may still be visible while the login view loads.
            if phase == .signIn, !signInPressed, recoveringFrom == error { return .idle }
            guard phase == .inspect, target != nil else { return .failed(error.message) }
            phase = .recover(error)
            return .progress("正在从上次登录错误页返回…")
        case .pressedRecovery:
            if case .recover(let error) = phase { recoveringFrom = error }
            phase = .signIn
            resetNavigation()
            return .progress("正在重新获取登录请求…")
        case .pressedSettings:
            settingsPressed = true
            return .progress("正在打开 Antigravity 设置…")
        case .pressedAccount:
            accountPressed = true
            return .progress("正在读取桌面端账号…")
        case .signedIn(let found):
            let email = found.lowercased()
            observedEmail = email
            guard let target else { return .checked(email) }
            if email == target.lowercased() {
                return phase == .inspect ? .alreadyCurrent(email) : .verified(email)
            }
            if phase == .inspect {
                phase = .signOut(email)
                return .progress("正在核对退出前的账号…")
            }
            // A stale account panel can briefly reappear as the app reloads.
            if mismatchCandidate == email { return .mismatch(email) }
            mismatchCandidate = email
            return .progress("桌面端显示了其他账号，正在再次核对…")
        case .signedOut:
            observedEmail = nil
            guard target != nil else { return .checked(nil) }
            guard phase == .inspect || phase == .confirm else { return .idle }
            phase = .signIn
            resetNavigation()
            return .progress("正在准备 Google 登录…")
        case .pressedSignOut:
            phase = .confirm
            observedEmail = nil
            return .progress("正在等待 Antigravity 退出登录…")
        case .pressedConfirmation:
            confirmationPressed = true
            return .progress("已确认退出，正在等待登录窗口…")
        case .pressedSignIn:
            signInPressed = true
            return .progress("正在等待桌面端生成登录链接…")
        case .copyAvailable:
            phase = .copy
            return .progress("正在读取本次登录链接…")
        case .identityChanged:
            return .failed("桌面端账号或窗口已变化，已停止操作。请重新检测当前账号。")
        case .ambiguousAccount:
            return .blocked("无法确认唯一的桌面账号。请打开“设置 → 账号”，检查是否隐藏了邮箱或打开了多个窗口。")
        case .unverifiedHub:
            return .blocked("无法核对 Antigravity 窗口来源。请打开本机桌面端主窗口。")
        case .treeFailure(let error): return .blocked(error.message)
        case .waiting: return .idle
        }
    }

    var timeoutMessage: String {
        switch phase {
        case .inspect:
            return "未读到当前账号。请在 Antigravity 打开“设置 → 账号”，然后重试。"
        case .signOut, .confirm:
            return "未确认桌面端已退出。请检查 Antigravity 的账号页或确认窗口。"
        case .recover, .signIn, .copy:
            return "未获取登录链接。请检查 Antigravity 登录窗口，或完成登录后点“检测当前账号”。"
        case .verify:
            return "等待超时。可在完成登录后点“检测当前账号”，无需重新退出。"
        }
    }
}
