import SwiftUI
import AppKit
import ApplicationServices
import Combine
import Darwin

@main
struct AgyAccountSwitcherApp: App {
    @NSApplicationDelegateAdaptor(SwitcherDelegate.self) private var delegate

    init() {
        if CommandLine.arguments.contains("--check-profiles") {
            let message: String
            do {
                let profiles = try ChromeProfileDiscovery.discover()
                message = "profiles=\(profiles.count) with_email=\(profiles.filter { $0.email != nil }.count)"
            } catch {
                let failure = error as NSError
                let underlying = failure.userInfo[NSUnderlyingErrorKey] as? NSError
                message = "profile_error=\(failure.domain) code=\(failure.code) underlying=\(underlying?.code ?? 0)"
            }
            FileHandle.standardOutput.write(Data((message + "\n").utf8))
            exit(EXIT_SUCCESS)
        }
        if CommandLine.arguments.contains("--check-accessibility") {
            let trusted = AXIsProcessTrusted()
            FileHandle.standardOutput.write(Data((trusted ? "authorized\n" : "not_authorized\n").utf8))
            exit(trusted ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        if CommandLine.arguments.contains("--diagnose-antigravity-ax") {
            Task.detached {
                let message = await DesktopAccessibilityDiagnostics.inspect()
                FileHandle.standardOutput.write(Data((message + "\n").utf8))
                exit(EXIT_SUCCESS)
            }
            dispatchMain()
        }
        if CommandLine.arguments.contains("--diagnose-google-ax") {
            Task.detached {
                let message = await DesktopAccessibilityDiagnostics.inspectChrome()
                FileHandle.standardOutput.write(Data((message + "\n").utf8))
                exit(EXIT_SUCCESS)
            }
            dispatchMain()
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuPanel(accounts: delegate.accounts, switcher: delegate.switcher, openWindow: delegate.openWindow)
        } label: {
            MenuIcon(switcher: delegate.switcher)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuIcon: View {
    @ObservedObject var switcher: DesktopSwitchController
    var body: some View {
        Image(systemName: switcher.needsUserAction ? "exclamationmark.circle" : (switcher.isRunning ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.left.arrow.right.circle"))
            .accessibilityLabel("Antigravity 账号切换")
    }
}

@MainActor
final class SwitcherDelegate: NSObject, NSApplicationDelegate {
    let accounts = AccountStore()
    let switcher = DesktopSwitchController()
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--show-accounts") { openWindow() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openWindow()
        return true
    }

    func openWindow() {
        if let window { window.makeKeyAndOrderFront(nil); return }
        let root = MenuPanel(accounts: accounts, switcher: switcher, standalone: true)
        let window = NSWindow(contentViewController: NSHostingController(rootView: root))
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.title = "AGY 账号切换"
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }
}

private struct MenuPanel: View {
    @ObservedObject var accounts: AccountStore
    @ObservedObject var switcher: DesktopSwitchController
    var openWindow: (() -> Void)? = nil
    var standalone = false
    @AppStorage("confirmGoogleDownload") private var confirmGoogleDownload = false
    @State private var pendingRemoval: SavedAccount?
    @State private var page: Page = .home
    @State private var editingAccount: SavedAccount?
    @State private var chromeProfiles: [ChromeProfile] = []
    @State private var discoveryError: String?
    @State private var name = ""
    @State private var email = ""
    @State private var profile = ""
    @State private var formError: String?
    @State private var manageError: String?
    @State private var showManualProfile = false
    @State private var accessibilityTrusted = AXIsProcessTrusted()
    private let trustRefresh = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    private enum Page { case home, manage, edit }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if page == .home || switcher.isRunning || switcher.needsUserAction {
                switchStatus
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                Divider()
            }
            Group {
                switch page {
                case .home: home
                case .manage: manage
                case .edit: editor
                }
            }
            .padding(14)
            Divider()
            footer
        }
        .frame(width: 386)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            refreshAccessibilityTrust()
        }
        .alert("移除账号映射？", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }), presenting: pendingRemoval) { account in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { remove(account) }
        } message: { account in
            Text("将从列表移除“\(account.name)”。Chrome 资料和桌面端登录状态会保留。")
        }
        .onReceive(trustRefresh) { _ in refreshAccessibilityTrust() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAccessibilityTrust()
        }
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: "arrow.left.arrow.right.circle")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 1) {
                Text("Antigravity 账号切换").font(.headline)
                Text("macOS \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") · Chrome 个人资料")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if page != .home {
                Button("返回") { page = page == .edit ? .manage : .home }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            } else {
                if !standalone {
                    Button { openWindow?() } label: {
                        Image(systemName: "macwindow")
                    }
                    .buttonStyle(.plain)
                    .help("打开独立窗口")
                    .accessibilityLabel("打开独立窗口")
                }
                Button { page = .manage } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.plain)
                .help("管理账号")
                .accessibilityLabel("管理账号")
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
    }

    private var switchStatus: some View {
        VStack(alignment: .leading, spacing: 9) {
            if switcher.isRunning {
                ProgressCard(switcher: switcher, floating: false)
            } else {
                HStack(alignment: .center) {
                    if let date = switcher.checkedAt {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("上次核对 · \(date, style: .time)").font(.caption2).foregroundStyle(.secondary)
                            Text(switcher.currentEmail ?? "未登录").font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        }
                    } else {
                        Text("桌面端账号未核对").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button("检测当前账号") { switcher.checkCurrent() }
                        .controlSize(.small)
                        .help("打开 Antigravity 账号设置并读取邮箱，不会退出登录")
                }
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: switcher.needsUserAction ? "exclamationmark.triangle" : (switcher.succeeded ? "checkmark.circle.fill" : "info.circle"))
                        .foregroundStyle(switcher.needsUserAction ? Color.orange : (switcher.succeeded ? .green : .secondary))
                    Text(switcher.status).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if switcher.canRetry, let target = switcher.target, accounts.accounts.contains(target) {
                        Button("重试") { startSwitching(to: target) }.controlSize(.small)
                    }
                }.font(.caption)
            }
        }
    }

    private func row(_ account: SavedAccount) -> some View {
        let directory = account.chromeProfileDirectory
        let profile = chromeProfiles.first { $0.directory == directory }
        return AccountRow(account: account, profileName: profile?.displayName ?? directory,
                          lastVerified: switcher.currentEmail?.lowercased() == account.email.lowercased(),
                          active: switcher.isRunning && switcher.target?.id == account.id,
                          missing: !DesktopSwitchController.existingChromeProfile(directory))
    }

    private var home: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let error = accounts.loadError {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if accounts.accounts.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("还没有账号映射").font(.subheadline.weight(.medium))
                    Text("为每个 Google 账号选择对应的 Chrome 个人资料。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("添加账号") { beginEditing(nil) }
                        .disabled(accounts.loadError != nil || switcher.isRunning)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 7)
            } else {
                Text("选择账号并重新登录").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(accounts.accounts) { account in
                            Button {
                                startSwitching(to: account)
                            } label: {
                                row(account)
                            }
                            .buttonStyle(AccountButtonStyle())
                            .help("切换到此账号")
                            .disabled(switcher.isRunning)
                        }
                    }
                }
                .frame(height: min(265, CGFloat(accounts.accounts.count) * 76))
                Text("切换会退出原账号。请先保存工作，二次验证由你完成。")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear(perform: refreshProfiles)
    }

    private var manage: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("账号映射").font(.subheadline.weight(.semibold))
                Spacer()
                Button { beginEditing(nil) } label: { Label("添加", systemImage: "plus") }
                    .disabled(accounts.loadError != nil || switcher.isRunning)
            }
            if accounts.accounts.isEmpty {
                Text("添加账号后，可以从菜单栏快速选择。")
                    .font(.caption).foregroundStyle(.secondary).padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(accounts.accounts) { account in
                            HStack(spacing: 6) {
                                Button {
                                    startSwitching(to: account)
                                } label: {
                                    row(account)
                                }
                                .buttonStyle(AccountButtonStyle())
                                .help("切换到此账号")
                                .disabled(switcher.isRunning)
                                Button { beginEditing(account) } label: { Image(systemName: "pencil") }
                                    .help("编辑账号")
                                    .accessibilityLabel("编辑账号")
                                Button(role: .destructive) { pendingRemoval = account } label: { Image(systemName: "trash") }
                                    .help("移除映射")
                                    .accessibilityLabel("移除映射")
                            }
                            .padding(.trailing, 7)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            .disabled(switcher.isRunning)
                        }
                    }
                }
                .frame(height: min(250, CGFloat(accounts.accounts.count) * 76))
            }
            if let error = accounts.loadError {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let manageError {
                Text(manageError).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Toggle("自动确认 Google 应用来源", isOn: $confirmGoogleDownload)
                .disabled(switcher.isRunning)
            Text("仅在你确认应用来自 Google 时开启。工具会核对签名、登录窗口、请求和邮箱，只点击来源确认页的“登录”。")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("点击账号会触发切换。编辑映射请点铅笔。")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear(perform: refreshProfiles)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(editingAccount == nil ? "添加账号" : "编辑账号")
                .font(.subheadline.weight(.semibold))
            labeledField("显示名称", placeholder: "例如：工作账号", text: $name)
            labeledField("Google 邮箱", placeholder: "name@example.com", text: $email)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Chrome 个人资料").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("重新检测", action: refreshProfiles).font(.caption).buttonStyle(.plain)
                }
                if !chromeProfiles.isEmpty && !showManualProfile {
                    Picker("Chrome 个人资料", selection: $profile) {
                        Text("选择个人资料").tag("")
                        ForEach(chromeProfiles) { item in
                            Text(profileLabel(item)).tag(item.directory)
                        }
                    }
                    .onChange(of: profile) { directory in
                        guard editingAccount == nil, let item = chromeProfiles.first(where: { $0.directory == directory }) else { return }
                        if email.isEmpty || chromeProfiles.contains(where: { $0.email == email }) { email = item.email ?? "" }
                        if name.isEmpty || chromeProfiles.contains(where: { $0.displayName == name }) { name = item.displayName }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField("例如：Default 或 Profile 1", text: $profile)
                        .textFieldStyle(.roundedBorder)
                }
                Button(showManualProfile ? "从检测到的资料选择" : "手动填写资料目录") {
                    showManualProfile.toggle()
                }
                .font(.caption2).buttonStyle(.plain).foregroundStyle(.blue)
                .disabled(chromeProfiles.isEmpty && showManualProfile)
                if let discoveryError {
                    Text(discoveryError).font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let hint = chromeProfiles.first(where: { $0.directory == profile })?.email,
               !email.isEmpty, email.lowercased() != hint.lowercased() {
                Text("与 Chrome 主邮箱不同。请确认该资料内也登录了目标邮箱。")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let formError {
                Text(formError).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("取消") { page = .manage }
                Spacer()
                Button("保存") { saveAccount() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(accounts.loadError != nil || switcher.isRunning)
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("退出工具") { NSApplication.shared.terminate(nil) }.disabled(switcher.isRunning)
                .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
            Spacer()
            if accessibilityTrusted {
                Text("辅助功能已授权")
                    .font(.caption).foregroundStyle(.secondary)
                    .help("当前运行的工具已获得辅助功能权限")
            } else {
                Button("辅助功能未就绪", action: requestAccessibilityTrust)
                    .buttonStyle(.plain).font(.caption).foregroundStyle(.blue)
                    .help("当前运行的工具无法使用辅助功能；点击检查权限")
            }
            if page == .home {
                Button("管理账号") { page = .manage }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(.blue)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
    }

    private func labeledField(_ title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(placeholder, text: text).textFieldStyle(.roundedBorder)
        }
    }

    private func startSwitching(to account: SavedAccount) {
        guard !switcher.isRunning else { return }
        page = .home
        refreshAccessibilityTrust()
        switcher.start(account)
    }

    private func refreshAccessibilityTrust() {
        let trusted = AXIsProcessTrusted()
        if accessibilityTrusted != trusted { accessibilityTrusted = trusted }
        switcher.accessibilityTrustDidChange(trusted)
    }

    private func requestAccessibilityTrust() {
        refreshAccessibilityTrust()
        guard !accessibilityTrusted else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        accessibilityTrusted = AXIsProcessTrustedWithOptions(options)
    }

    private func beginEditing(_ account: SavedAccount?) {
        refreshProfiles()
        editingAccount = account
        name = account?.name ?? ""
        email = account?.email ?? ""
        profile = account?.chromeProfileDirectory ?? ""
        showManualProfile = chromeProfiles.isEmpty || (account != nil && !chromeProfiles.contains { $0.directory == profile })
        formError = nil
        page = .edit
    }

    private func refreshProfiles() {
        do {
            chromeProfiles = try ChromeProfileDiscovery.discover()
            discoveryError = chromeProfiles.isEmpty ? "未检测到 Chrome 资料，可手动填写目录。" : nil
        } catch {
            chromeProfiles = []
            discoveryError = "暂时无法读取 Chrome 资料，可手动填写目录。"
        }
    }

    private func profileLabel(_ profile: ChromeProfile) -> String {
        if let hint = profile.email, !hint.isEmpty {
            return "\(profile.displayName) · \(hint) (\(profile.directory))"
        }
        return "\(profile.displayName) (\(profile.directory))"
    }

    private func saveAccount() {
        do {
            try accounts.save(SavedAccount(id: editingAccount?.id ?? UUID(), name: name,
                                           email: email, chromeProfileDirectory: profile))
            page = .manage
            formError = nil
        } catch {
            formError = error.localizedDescription
        }
    }

    private func remove(_ account: SavedAccount) {
        do { try accounts.remove(id: account.id); manageError = nil }
        catch { manageError = error.localizedDescription }
    }
}

private struct AccountRow: View {
    let account: SavedAccount
    let profileName: String
    let lastVerified: Bool
    let active: Bool
    let missing: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.fill")
                .font(.system(size: 25)).foregroundStyle(.blue.opacity(0.8))
            VStack(alignment: .leading, spacing: 2) {
                Text(account.name).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(account.email).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(missing ? "资料不可用，请编辑映射" : profileName)
                    .font(.caption2).foregroundStyle(missing ? Color.orange : .secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if active {
                Text("切换中").font(.caption).foregroundStyle(.blue)
            } else if lastVerified {
                Label("上次核对", systemImage: "checkmark.circle.fill").font(.caption2).foregroundStyle(.green)
            } else {
                Image(systemName: "arrow.right.circle").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct AccountButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(9)
            .background(configuration.isPressed ? Color.accentColor.opacity(0.16) : Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 9))
    }
}
