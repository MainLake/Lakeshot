import AppKit
import CoreDomain
import Foundation
import LakeshotDesignSystem
import SwiftUI

/// Actions triggered directly from the Quick Access floating corner preview.
public enum QuickOverlayAction: Sendable {
    case copy
    case save
    case annotate
    case pin
    case ocr
    case airDrop
    case dismiss
}

/// Movable floating preview panel (defaults to bottom-right corner) separating window repositioning
/// from image file Drag & Drop so users can park the card anywhere while working.
@MainActor
public final class QuickAccessOverlayController {
    private var panel: NSPanel?
    private var autoDismissTask: Task<Void, Never>?
    private var isTimerLocked = false

    public init() {}

    public func present(
        artifact: CapturedArtifact,
        dragFileURL: URL?,
        corner: PreviewCornerPosition,
        durationSeconds: Double,
        onAction: @escaping @MainActor (QuickOverlayAction) -> Void
    ) {
        dismiss()
        isTimerLocked = false

        let screenFrame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let panelSize = CGSize(width: 356, height: 266)
        let origin = Self.calculateOrigin(for: corner, panelSize: panelSize, in: screenFrame)

        let panel = NSPanel(
            contentRect: CGRect(origin: origin, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let rootView = QuickAccessCardView(
            artifact: artifact,
            dragFileURL: dragFileURL,
            onHoverChanged: { [weak self] hovering in
                guard let self else { return }
                if hovering || self.isTimerLocked {
                    self.autoDismissTask?.cancel()
                } else {
                    self.scheduleAutoDismiss(seconds: durationSeconds, onAction: onAction)
                }
            },
            onToggleKeepOpen: { [weak self] locked in
                self?.isTimerLocked = locked
                if locked {
                    self?.autoDismissTask?.cancel()
                } else {
                    self?.scheduleAutoDismiss(seconds: durationSeconds, onAction: onAction)
                }
            },
            onTrigger: { [weak self] action in
                if action != .copy && action != .ocr {
                    self?.dismiss()
                }
                onAction(action)
            }
        )

        panel.contentView = NSHostingView(rootView: rootView)
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 1.0
        }

        self.panel = panel
        scheduleAutoDismiss(seconds: durationSeconds, onAction: onAction)
    }

    public func dismiss() {
        autoDismissTask?.cancel()
        autoDismissTask = nil
        panel?.contentView = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    private static func calculateOrigin(
        for corner: PreviewCornerPosition,
        panelSize: CGSize,
        in visibleFrame: CGRect
    ) -> CGPoint {
        let margin: CGFloat = 22
        switch corner {
        case .bottomRight:
            return CGPoint(
                x: visibleFrame.maxX - panelSize.width - margin,
                y: visibleFrame.minY + margin
            )
        case .bottomLeft:
            return CGPoint(
                x: visibleFrame.minX + margin,
                y: visibleFrame.minY + margin
            )
        case .topRight:
            return CGPoint(
                x: visibleFrame.maxX - panelSize.width - margin,
                y: visibleFrame.maxY - panelSize.height - margin
            )
        case .topLeft:
            return CGPoint(
                x: visibleFrame.minX + margin,
                y: visibleFrame.maxY - panelSize.height - margin
            )
        }
    }

    private func scheduleAutoDismiss(
        seconds: Double,
        onAction: @escaping @MainActor (QuickOverlayAction) -> Void
    ) {
        autoDismissTask?.cancel()
        guard seconds > 0, !isTimerLocked else { return }
        autoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, !self.isTimerLocked else { return }
            self.dismiss()
            onAction(.dismiss)
        }
    }
}

private struct QuickAccessCardView: View {
    let artifact: CapturedArtifact
    let dragFileURL: URL?
    let onHoverChanged: (Bool) -> Void
    let onToggleKeepOpen: (Bool) -> Void
    let onTrigger: (QuickOverlayAction) -> Void

    @State private var feedbackBadge: String?
    @State private var keepOpenLocked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            // Dedicated Window Move Handle Bar
            HStack(spacing: 8) {
                ZStack {
                    HStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.secondary)
                        Text("Drag bar to reposition · \(artifact.pixelWidth)×\(artifact.pixelHeight)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    WindowDragHandleView()
                }
                .frame(height: 24)
                .help("Drag this bar to move the preview card anywhere on screen")

                Button {
                    keepOpenLocked.toggle()
                    onToggleKeepOpen(keepOpenLocked)
                } label: {
                    Image(systemName: keepOpenLocked ? "lock.fill" : "lock.open")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(keepOpenLocked ? LakeshotTheme.accentPrimary : .secondary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help(keepOpenLocked ? "Preview stays open until closed" : "Keep preview open")

                Button {
                    onTrigger(.dismiss)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("Close preview")
            }

            // Thumbnail Area (Dedicated to Drag & Drop File out to other apps!)
            ZStack(alignment: .bottomLeading) {
                Image(decorative: artifact.image, scale: artifact.scaleFactor)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 332, height: 142)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
                    )
                    .onDrag {
                        if let dragFileURL {
                            return NSItemProvider(object: dragFileURL as NSURL)
                        }
                        return NSItemProvider()
                    }

                HStack(spacing: 5) {
                    Image(systemName: "hand.draw.fill")
                        .font(.system(size: 10.5))
                    Text(feedbackBadge ?? "Drag image to drop into any app")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(
                        feedbackBadge != nil
                            ? LakeshotTheme.accentPrimary
                            : Color.black.opacity(0.76)
                    )
                )
                .padding(8)
                .allowsHitTesting(false)
            }

            // High-Contrast Labeled Action Row
            HStack(spacing: 6) {
                actionButton("Copy", icon: "doc.on.doc") {
                    feedbackBadge = "Copied to Clipboard!"
                    onTrigger(.copy)
                }
                actionButton("Edit", icon: "pencil.and.outline") {
                    onTrigger(.annotate)
                }
                actionButton("Pin", icon: "pin.fill") {
                    onTrigger(.pin)
                }
                actionButton("OCR", icon: "text.viewfinder") {
                    feedbackBadge = "Copied OCR Text!"
                    onTrigger(.ocr)
                }
                actionButton("Save", icon: "square.and.arrow.down") {
                    onTrigger(.save)
                }
                actionButton("AirDrop", icon: "paperplane.fill") {
                    onTrigger(.airDrop)
                }
            }
        }
        .padding(12)
        .lakeshotGlassCard(cornerRadius: 16)
        .onHover(perform: onHoverChanged)
    }

    private func actionButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LakeshotTheme.accentPrimary)
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LakeshotTheme.elevatedControlFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
