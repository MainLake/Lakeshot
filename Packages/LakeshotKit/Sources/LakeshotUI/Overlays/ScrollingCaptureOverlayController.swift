import AppKit
import CoreDomain
import Foundation
import LakeshotDesignSystem
import Observation
import SwiftUI

/// Buttons of the floating scrolling-capture control panel.
public enum ScrollingCaptureOverlayAction: Sendable {
    case done
    case cancel
}

/// Shows a frame around the region being captured plus a small floating panel with the stitched height
/// and Done / Cancel while the user scrolls. Both panels belong to Lakeshot, so the capture filter
/// (which excludes the app's own windows) never records them.
@MainActor
public final class ScrollingCaptureOverlayController {
    private static let frameOutset: CGFloat = 4
    private static let controlPanelSize = CGSize(width: 388, height: 64)

    private var framePanel: NSPanel?
    private var controlPanel: NSPanel?
    private var model: ScrollingCaptureHUDModel?

    public init() {}

    /// - Parameters:
    ///   - regionInScreen: captured region in global AppKit screen coordinates (bottom-left origin).
    ///   - screenFrame: frame of the screen that contains the region.
    public func present(
        regionInScreen: CGRect,
        screenFrame: CGRect,
        onAction: @escaping @MainActor (ScrollingCaptureOverlayAction) -> Void
    ) {
        dismiss()

        let framePanel = NSPanel(
            contentRect: regionInScreen.insetBy(dx: -Self.frameOutset, dy: -Self.frameOutset),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        framePanel.level = .statusBar
        framePanel.isOpaque = false
        framePanel.backgroundColor = .clear
        framePanel.hasShadow = false
        framePanel.ignoresMouseEvents = true
        framePanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        framePanel.contentView = RegionFrameView(outset: Self.frameOutset)
        framePanel.orderFrontRegardless()
        self.framePanel = framePanel

        let model = ScrollingCaptureHUDModel()
        self.model = model

        let controlPanel = NSPanel(
            contentRect: CGRect(
                origin: Self.controlPanelOrigin(for: regionInScreen, in: screenFrame),
                size: Self.controlPanelSize
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        controlPanel.level = .statusBar
        controlPanel.isOpaque = false
        controlPanel.backgroundColor = .clear
        controlPanel.hasShadow = false
        controlPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        controlPanel.contentView = NSHostingView(
            rootView: ScrollingCaptureHUDView(model: model, onAction: onAction)
        )
        controlPanel.orderFrontRegardless()
        self.controlPanel = controlPanel
    }

    public func update(_ progress: ScrollingCaptureProgress) {
        model?.progress = progress
    }

    /// Disables the buttons while the final image is being assembled.
    public func showFinishing() {
        model?.isFinishing = true
    }

    public func dismiss() {
        for panel in [framePanel, controlPanel] {
            panel?.contentView = nil
            panel?.orderOut(nil)
            panel?.close()
        }
        framePanel = nil
        controlPanel = nil
        model = nil
    }

    /// Below the region when there is room, otherwise above it, otherwise inside its bottom edge.
    private static func controlPanelOrigin(for region: CGRect, in screenFrame: CGRect) -> CGPoint {
        let size = controlPanelSize
        let gap: CGFloat = 14
        let margin: CGFloat = 8

        var y = region.minY - gap - size.height
        if y < screenFrame.minY + margin {
            y = region.maxY + gap
            if y + size.height > screenFrame.maxY - margin {
                y = region.minY + gap
            }
        }
        let x = min(
            max(region.midX - size.width / 2, screenFrame.minX + margin),
            screenFrame.maxX - size.width - margin
        )
        return CGPoint(x: x, y: y)
    }
}

@MainActor
@Observable
private final class ScrollingCaptureHUDModel {
    var progress: ScrollingCaptureProgress?
    var isFinishing = false
}

/// Accent border drawn just outside the captured region.
private final class RegionFrameView: NSView {
    private let outset: CGFloat

    init(outset: CGFloat) {
        self.outset = outset
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let lineWidth: CGFloat = 2
        let rect = bounds.insetBy(dx: outset - lineWidth / 2, dy: outset - lineWidth / 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
        path.lineWidth = lineWidth
        NSColor(LakeshotTheme.accentPrimary).setStroke()
        path.stroke()
    }
}

private struct ScrollingCaptureHUDView: View {
    let model: ScrollingCaptureHUDModel
    let onAction: @MainActor (ScrollingCaptureOverlayAction) -> Void

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(LakeshotTheme.accentPrimary.opacity(0.14))
                    .frame(width: 30, height: 30)
                Image(systemName: "arrow.down.to.line.compact")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(LakeshotTheme.accentPrimary)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(heightLabel)
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                Text(statusLabel)
                    .font(.system(size: 10.5))
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button("Cancel") { onAction(.cancel) }
                .buttonStyle(HUDButtonStyle(isProminent: false))
                .keyboardShortcut(.cancelAction)

            Button("Done") { onAction(.done) }
                .buttonStyle(HUDButtonStyle(isProminent: true))
                .keyboardShortcut(.defaultAction)
        }
        .disabled(model.isFinishing)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowDragHandleView())
        .background(
            RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusMedium, style: .continuous)
                .fill(LakeshotTheme.panelBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusMedium, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
        )
    }

    private var heightLabel: String {
        guard let progress = model.progress else { return "Scrolling Capture" }
        return "\(progress.pixelWidth) × \(progress.stitchedPixelHeight) px"
    }

    private var statusLabel: String {
        if model.isFinishing { return "Stitching image…" }
        guard let progress = model.progress else { return "Starting…" }
        if progress.hasReachedHeightLimit { return "Maximum height reached — press Done" }
        if progress.isTrackingLost { return "Lost track — scroll back up a little, then slower" }
        return "Scroll down slowly, then press Done"
    }

    private var statusColor: Color {
        guard !model.isFinishing, let progress = model.progress else { return .secondary }
        return progress.hasReachedHeightLimit || progress.isTrackingLost ? .orange : .secondary
    }
}

private struct HUDButtonStyle: ButtonStyle {
    let isProminent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(isProminent ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusSmall, style: .continuous)
                    .fill(isProminent
                        ? AnyShapeStyle(LakeshotTheme.brandGradient)
                        : AnyShapeStyle(LakeshotTheme.elevatedControlFill))
            )
            .overlay(
                RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusSmall, style: .continuous)
                    .strokeBorder(Color.primary.opacity(isProminent ? 0 : 0.12), lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
