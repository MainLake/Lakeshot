import AppKit
import LakeshotDesignSystem
import SwiftUI

/// Short message at the top of the active display. Never takes focus or blocks clicks.
@MainActor
final class ToastController {
    enum Style {
        case success, warning
        /// Stays until dismissed or replaced.
        case progress
    }

    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    func show(_ message: String, style: Style) {
        guard let screen = ScreenPlacement.screenUnderPointer() else { return }
        dismiss()

        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = NSHostingView(rootView: ToastView(message: message, style: style))
        panel.contentView = view
        panel.setContentSize(view.fittingSize)
        let visible = screen.visibleFrame
        panel.setFrameTopLeftPoint(CGPoint(x: visible.midX - panel.frame.width / 2, y: visible.maxY - 4))
        panel.orderFrontRegardless()
        self.panel = panel

        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
        guard style != .progress else { return }
        dismissTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(style == .success ? 2.2 : 6)) } catch { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        panel?.contentView = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct ToastView: View {
    let message: String
    let style: ToastController.Style

    /// Long messages wrap at a fixed width, so the card grows with them.
    private var isLong: Bool {
        (message as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .medium)]).width > 416
    }

    private var icon: String {
        switch style {
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .progress: "text.viewfinder"
        }
    }

    private var tint: Color {
        switch style {
        case .success: LakeshotTheme.successEmerald
        case .warning: .orange
        case .progress: LakeshotTheme.accentPrimary
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: isLong ? 420 : nil, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .lakeshotGlassCard()
        // Room for the shadow inside the transparent panel.
        .padding(EdgeInsets(top: 12, leading: 28, bottom: 36, trailing: 28))
    }
}
