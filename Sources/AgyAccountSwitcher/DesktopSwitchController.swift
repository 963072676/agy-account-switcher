import AppKit
import ApplicationServices
import Combine

@MainActor
final class DesktopSwitchController: ObservableObject {
    @Published private(set) var status = "选择账号开始切换，或先检测桌面端账号。"
    @Published private(set) var isRunning = false
    @Published private(set) var needsUserAction = false
    @Published private(set) var phase = SwitchFlow.Phase.inspect
    @Published private(set) var target: SavedAccount?
    @Published private(set) var currentEmail: String?
    @Published private(set) var checkedAt: Date?
    @Published private(set) var startedAt = Date()
    @Published private(set) var canRetry = false
    @Published private(set) var canRecopy = false
    @Published private(set) var succeeded = false
    @Published var showProgress = true

    private let accessibility = DesktopAccessibility()
    private let isAccessibilityTrusted: () -> Bool
    private var task: Task<Void, Never>?
    private var awaitingAccessibility = false
    private var recopy = false
    private var refresh = false
    private var progressPanel: ProgressPanel?

    init(isAccessibilityTrusted: @escaping () -> Bool = { AXIsProcessTrusted() }) {
        self.isAccessibilityTrusted = isAccessibilityTrusted
    }

    func revealProgress() {
        let panel = progressPanel ?? ProgressPanel()
        progressPanel = panel
        panel.present(self)
    }

    func dismissProgress() { progressPanel?.hide() }

    func start(email: String, chromeProfileDirectory: String) {
        start(SavedAccount(name: email, email: email, chromeProfileDirectory: chromeProfileDirectory))
    }

    func checkCurrent() { begin(nil) }
    func start(_ account: SavedAccount) { begin(account) }
    func retryCopy() { if isRunning && canRecopy { recopy = true } }
    func checkAgain() { if isRunning { refresh = true } }

    private func begin(_ account: SavedAccount?) {
        guard !isRunning else { return }
        dismissProgress()
        awaitingAccessibility = false
        target = account
        phase = .inspect
        canRetry = false
        succeeded = false
        recopy = false
        refresh = false
        canRecopy = false
        if let account, !AccountValidation.validEmail(account.email) {
            finish("请输入完整的 Google 账号邮箱。", action: true)
            return
        }
        guard isAccessibilityTrusted() else {
            awaitingAccessibility = true
            finish("需要辅助功能权限。请点击下方的权限按钮，授权后重新选择账号。", action: true)
            return
        }
        let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome")
        if let account {
            guard chrome != nil else {
                finish("未找到 Google Chrome，请检查安装位置。", action: true)
                return
            }
            guard Self.existingChromeProfile(account.chromeProfileDirectory) else {
                finish("Chrome 资料目录不可用。请在“管理账号”中重新选择已有资料。", action: true)
                return
            }
        }
        startedAt = Date()
        isRunning = true
        needsUserAction = false
        status = "正在检查 Antigravity 桌面端…"
        if showProgress { revealProgress() }
        task = Task { [weak self] in
            await self?.run(account: account, chrome: chrome)
        }
    }

    func cancel() {
        guard isRunning else { return }
        task?.cancel()
        task = nil
        canRetry = true
        isRunning = false
        needsUserAction = false
        status = phase == .inspect ? "已取消检测。" : "已停止自动操作。已发出的登录或退出请求仍可能完成。"
        dismissProgress()
    }

    func accessibilityTrustDidChange(_ trusted: Bool) {
        guard trusted, awaitingAccessibility, !isRunning else { return }
        awaitingAccessibility = false
        needsUserAction = false
        status = "辅助功能已授权，请重新选择账号。"
    }

    private func finish(_ message: String, action: Bool = false) {
        status = message
        needsUserAction = action
        canRetry = action
        isRunning = false
        succeeded = !action
        task = nil
    }

    private func update(_ message: String, action: Bool = false) {
        if status != message { status = message }
        if needsUserAction != action { needsUserAction = action }
    }

    private func record(_ email: String?) {
        currentEmail = email
        checkedAt = Date()
    }

    private static func applications(_ bundle: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundle).filter { !$0.isTerminated }
    }

    private func desktop() async -> NSRunningApplication? {
        let id = "com.google.antigravity"
        if Self.applications(id).isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            update("正在启动 Antigravity…")
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
        guard !Task.isCancelled else { return nil }
        let apps = Self.applications(id)
        guard apps.count == 1 else {
            finish(apps.isEmpty ? "无法启动 Antigravity，请检查桌面应用。" : "检测到多个 Antigravity 实例，请只保留一个后再试。", action: true)
            return nil
        }
        return apps[0]
    }

    private func run(account: SavedAccount?, chrome: URL?) async {
        guard let app = await desktop(), !Task.isCancelled else { return }
        let pid = app.processIdentifier
        var flow = SwitchFlow(target: account?.email)
        var auth: AuthLink?
        var accountClicked = false
        var continuedPages = Set<String>()
        var copyAttempted = false
        var clipboardCount = 0
        var lastProblem: String?
        var loginStart: TimeInterval?
        var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
        var progress = SwitchProgress(now: now)
        let deadline = now + 600
        update("正在核对桌面端当前账号…")

        while !Task.isCancelled && now < deadline {
            guard isAccessibilityTrusted() else {
                awaitingAccessibility = true
                finish("辅助功能权限已失效。请重新授权后再试。", action: true)
                return
            }
            guard !app.isTerminated, app.bundleIdentifier == "com.google.antigravity" else {
                finish("切换过程中 Antigravity 已关闭。请重新检测桌面账号。", action: true)
                return
            }
            if refresh {
                refresh = false
                flow.resetNavigation()
                update("正在重新检测桌面账号…")
            }
            if phase == .copy, let account, let chrome {
                var link: AuthLink?
                let board = NSPasteboard.general
                if !copyAttempted || recopy {
                    recopy = false
                    copyAttempted = true
                    canRecopy = false
                    update("正在从 Antigravity 复制登录链接…")
                    link = await LoginClipboard.copy(pid: pid, using: accessibility)
                    guard !Task.isCancelled else { return }
                    clipboardCount = board.changeCount
                    if link == nil {
                        canRecopy = true
                        update("未读到有效链接。请点“重新复制”，也可在 Antigravity 前台点击“复制登录链接”或自行完成登录。", action: true)
                    }
                } else if clipboardCount != board.changeCount {
                    clipboardCount = board.changeCount
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                       await accessibility.hasCopyLink(pid: pid), !Task.isCancelled,
                       board.changeCount == clipboardCount,
                       let value = board.string(forType: .string) {
                        link = AuthLink(value)
                    }
                }
                guard !Task.isCancelled else { return }
                if let link {
                    canRecopy = false
                    update("正在打开指定的 Chrome 个人资料…")
                    let existing = Self.applications("com.google.Chrome")
                    await accessibility.prepareBrowser(pid: existing.count == 1 ? existing[0].processIdentifier : nil)
                    guard !Task.isCancelled else { return }
                    let opened = await Self.openInChrome(link.url, application: chrome, profile: account.chromeProfileDirectory)
                    guard !Task.isCancelled else { return }
                    if opened {
                        auth = link
                        flow.browserOpened()
                        phase = flow.phase
                        loginStart = now
                        update("正在识别 Google 登录页和目标邮箱…")
                    } else {
                        canRecopy = true
                        update("未确认 Chrome 已打开。请检查目标资料，必要时点“重新复制”。", action: true)
                    }
                }
            }

            // Only a real logout requires preflight. Take a fresh snapshot again at copy time.
            if case .signOut = flow.phase, ClipboardSnapshot.capture() == nil {
                finish("剪贴板内容过大或暂时无法备份，未退出原账号。请保存剪贴板内容，复制一段短文本后重试。", action: true)
                return
            }
            let observation = await accessibility.desktopStep(pid: pid, step: flow.step)
            guard !Task.isCancelled else { return }
            let effect = flow.accept(observation)
            if phase != flow.phase { phase = flow.phase }
            switch effect {
            case let .checked(email):
                record(email)
                finish(email == nil ? "桌面端尚未登录，可直接选择账号。" : "已从桌面端账号设置核对邮箱。")
                return
            case let .alreadyCurrent(email):
                record(email)
                finish("已是目标账号，无需退出或重新登录。")
                return
            case let .verified(email):
                record(email)
                finish("切换成功，已核对桌面端邮箱。")
                return
            case let .mismatch(email):
                record(email)
                finish("实际登录的是其他账号，已停止。请核对 Chrome 资料和当前邮箱后再试。", action: true)
                return
            case let .failed(message):
                checkedAt = nil
                currentEmail = nil
                finish(message, action: true)
                return
            case let .progress(message):
                if case .signOut = phase {
                    record(flow.observedEmail)
                } else if observation == .pressedSignOut || observation == .signedOut {
                    currentEmail = nil
                    checkedAt = nil
                }
                progress.advance(now: now)
                lastProblem = nil
                update(message)
            case let .blocked(problem):
                lastProblem = problem
                if phase != .verify && phase != .copy { update(problem, action: true) }
            case .idle: break
            }

            // A transient desktop reload must not starve the browser step.
            if phase == .verify, let account, let auth, let loginStart,
               observation != .pressedSettings, observation != .pressedAccount,
               flow.observedEmail == nil {
                let apps = Self.applications("com.google.Chrome")
                if apps.count == 1 {
                    let result = await accessibility.browserStep(pid: apps[0].processIdentifier, email: account.email,
                        link: auth, confirmDownload: UserDefaults.standard.bool(forKey: "confirmGoogleDownload"), allowAccount: !accountClicked,
                        allowContinue: continuedPages.count < 2 && auth.routineConsentAllowed, previousPages: continuedPages)
                    guard !Task.isCancelled else { return }
                    switch result {
                    case .selectedAccount:
                        accountClicked = true
                        update("已选择目标 Google 账号，正在等待授权…")
                    case .confirmedDownload:
                        update("已核对 Google 签名和目标账号，正在等待登录返回…")
                    case let .continued(page):
                        continuedPages.insert(page)
                        update("已继续登录，正在等待桌面端确认…")
                    case let .needsUser(message):
                        update(message, action: true)
                    case .waiting:
                        if now - loginStart > 6 {
                            update(lastProblem ?? "等待桌面端返回。若 Chrome 还有验证提示，请按提示完成。", action: true)
                        }
                    }
                } else if now - loginStart > 6 {
                    update("无法确认唯一的 Chrome 实例。请在目标个人资料中完成登录。", action: true)
                }
            }
            if !phase.interactive && progress.stalled(now: now) {
                finish(lastProblem ?? flow.timeoutMessage, action: true)
                return
            }
            let pause: UInt64 = phase == .copy ? 1_200 : (phase.interactive ? (needsUserAction ? 1_300 : 600) : 360)
            do { try await Task.sleep(nanoseconds: pause * 1_000_000) } catch { return }
        }
        if !Task.isCancelled { finish(flow.timeoutMessage, action: true) }
    }

    static func existingChromeProfile(_ name: String) -> Bool {
        guard ChromeLaunchPolicy.validProfile(name) else { return false }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = support.appendingPathComponent("Google/Chrome", isDirectory: true).resolvingSymlinksInPath()
        let candidate = root.appendingPathComponent(name, isDirectory: true).resolvingSymlinksInPath()
        guard candidate.deletingLastPathComponent() == root, candidate.lastPathComponent == name else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory) && isDirectory.boolValue
            && FileManager.default.fileExists(atPath: candidate.appendingPathComponent("Preferences").path)
    }

    private static func openInChrome(_ url: URL, application: URL, profile: String) async -> Bool {
        // A new launch carries the profile and URL together to Chrome's existing singleton.
        // No shell, script, app modification, or default-browser change is involved.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = true
        configuration.allowsRunningApplicationSubstitution = false
        configuration.arguments = ["--new-window"] + ChromeLaunchPolicy.arguments(profile: profile, url: url)
        return await withCheckedContinuation { continuation in
            let completion = OneShotResult { continuation.resume(returning: $0) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { completion.resolve(false) }
            NSWorkspace.shared.openApplication(at: application, configuration: configuration) { app, error in
                completion.resolve(app != nil && error == nil)
            }
        }
    }
}
