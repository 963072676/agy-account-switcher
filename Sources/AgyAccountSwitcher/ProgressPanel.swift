import SwiftUI
import AppKit

/// Non-activating so that the login window keeps keyboard focus.
@MainActor
final class ProgressPanel {
    private var panel: NSPanel?

    func present(_ controller: DesktopSwitchController) {
        hide()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 344, height: 174),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.title = "AGY 切换进度"
        let card = ProgressCard(switcher: controller, floating: true)
            .padding(15)
            .frame(width: 344, height: 174, alignment: .topLeading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        panel.contentView = NSHostingView(rootView: card)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: frame.maxX - 364, y: frame.minY + 194))
        }
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func hide() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}

struct ProgressCard: View {
    @ObservedObject var switcher: DesktopSwitchController
    let floating: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: switcher.isRunning ? "arrow.triangle.2.circlepath" : (switcher.succeeded ? "checkmark.circle.fill" : "exclamationmark.circle"))
                    .foregroundStyle(switcher.needsUserAction ? Color.orange : (switcher.succeeded ? .green : .blue))
                Text(switcher.isRunning ? switcher.phase.title : (switcher.succeeded ? "核对完成" : "需要处理"))
                    .font(.headline)
                Spacer()
                if switcher.isRunning {
                    Text(switcher.startedAt, style: .timer).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: 52, alignment: .trailing)
                }
                if floating {
                    Button { switcher.dismissProgress() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("隐藏进度，任务将继续").accessibilityLabel("隐藏进度")
                }
            }
            if let target = switcher.target {
                HStack {
                    Text(target.email).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(target.chromeProfileDirectory).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 4) {
                    ForEach(1...4, id: \.self) { step in
                        Capsule().fill(step <= (switcher.succeeded ? 4 : switcher.phase.stage) ? Color.accentColor : Color.secondary.opacity(0.2))
                            .frame(height: 3)
                    }
                }
            } else if let email = switcher.currentEmail, !switcher.isRunning {
                Text(email).lineLimit(1).truncationMode(.middle)
            }
            Text(switcher.status)
                .font(.caption)
                .foregroundStyle(switcher.needsUserAction ? Color.primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
            if floating { Spacer(minLength: 0) }
            HStack {
                if switcher.isRunning {
                    if switcher.canRecopy {
                        Button("重新复制") { switcher.retryCopy() }
                    }
                    if switcher.phase.interactive {
                        Button("重新核对") { switcher.checkAgain() }
                    }
                    if !floating {
                        Button("显示浮窗") { switcher.revealProgress() }
                    }
                    Spacer()
                    Button("取消") { switcher.cancel() }
                } else if floating {
                    Spacer()
                    Button("关闭") { switcher.dismissProgress() }
                }
            }.controlSize(.small)
        }
        .task(id: switcher.isRunning) {
            if floating && !switcher.isRunning && switcher.succeeded {
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
                if !Task.isCancelled && !switcher.isRunning { switcher.dismissProgress() }
            }
        }
    }
}
