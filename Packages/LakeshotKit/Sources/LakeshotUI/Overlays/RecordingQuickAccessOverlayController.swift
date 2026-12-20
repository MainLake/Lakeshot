import AppKit
import CoreDomain
import Foundation
import LakeshotDesignSystem
import SwiftUI

/// Actions triggered from the floating card shown after a recording is saved.
public enum RecordingOverlayAction: Sendable {
    case revealInFinder
    case copyFile
    case trim
    case exportGIF
    case dismiss
}

/// Floating post-recording card: the video counterpart of `QuickAccessOverlayController`.
/// Non-activating, movable from its drag bar, auto-hides unless hovered or locked open.
@MainActor
public final class RecordingQuickAccessOverlayController {
    private var panel: NSPanel?
    private var autoDismissTask: Task<Void, Never>?
    private var isTimerLocked = false

    public init() {}

    public func present(
        summary: RecordedVideoSummary,
        thumbnail: CGImage?,
        corner: PreviewCornerPosition,
        durationSeconds: Double,
        onAction: @escaping @MainActor (RecordingOverlayAction) -> Void
    ) {
        dismiss()
        isTimerLocked = false

        let screenFrame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let panelSize = CGSize(width: 356, height: 250)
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

        let rootView = RecordingQuickAccessCardView(
            summary: summary,
            thumbnail: thumbnail,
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
                if action != .copyFile {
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
            return CGPoint(x: visibleFrame.maxX - panelSize.width - margin, y: visibleFrame.minY + margin)
        case .bottomLeft:
            return CGPoint(x: visibleFrame.minX + margin, y: visibleFrame.minY + margin)
        case .topRight:
            return CGPoint(
                x: visibleFrame.maxX - panelSize.width - margin,
                y: visibleFrame.maxY - panelSize.height - margin
            )
        case .topLeft:
            return CGPoint(x: visibleFrame.minX + margin, y: visibleFrame.maxY - panelSize.height - margin)
        }
    }

    private func scheduleAutoDismiss(
        seconds: Double,
        onAction: @escaping @MainActor (RecordingOverlayAction) -> Void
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

/// Shared text formatting for recorded video facts (card + trim window).
enum RecordingSummaryFormatter {
    /// `75.4` -> `1:15`
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// `75.44` -> `1:15.4`
    static func preciseClock(_ seconds: Double) -> String {
        let tenths = max(0, Int((seconds * 10).rounded()))
        return String(format: "%d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
    }

    static func fileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct RecordingQuickAccessCardView: View {
    let summary: RecordedVideoSummary
    let thumbnail: CGImage?
    let onHoverChanged: (Bool) -> Void
    let onToggleKeepOpen: (Bool) -> Void
    let onTrigger: (RecordingOverlayAction) -> Void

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
                        Text("Recording saved · \(summary.pixelWidth)×\(summary.pixelHeight)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    WindowDragHandleView()
                }
                .frame(height: 24)
                .help("Drag this bar to move the recording card anywhere on screen")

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
                .help(keepOpenLocked ? "Card stays open until closed" : "Keep card open")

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
                .help("Close card")
            }

            // Video thumbnail (drag it out to drop the video file into any app)
            ZStack(alignment: .bottomLeading) {
                thumbnailImage
                    .frame(width: 332, height: 142)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
                    )
                    .overlay(
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 34))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.black.opacity(0.55))
                            .allowsHitTesting(false)
                    )
                    .onDrag {
                        NSItemProvider(object: summary.fileURL as NSURL)
                    }
                    .help("Drag to drop \(summary.fileURL.lastPathComponent) into any app")

                HStack(spacing: 5) {
                    Image(systemName: feedbackBadge == nil ? "film" : "checkmark")
                        .font(.system(size: 10.5))
                    Text(feedbackBadge ?? "\(RecordingSummaryFormatter.clock(summary.durationSeconds)) · \(RecordingSummaryFormatter.fileSize(summary.fileSizeBytes))")
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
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
                actionButton("Reveal in Finder", icon: "folder", hugsTitle: true) {
                    onTrigger(.revealInFinder)
                }
                actionButton("Copy file", icon: "doc.on.doc") {
                    feedbackBadge = "File copied to Clipboard!"
                    onTrigger(.copyFile)
                }
                actionButton("Trim", icon: "scissors") {
                    onTrigger(.trim)
                }
                actionButton("Export GIF", icon: "photo.stack") {
                    onTrigger(.exportGIF)
                }
            }
        }
        .padding(12)
        .lakeshotGlassCard(cornerRadius: 16)
        .onHover(perform: onHoverChanged)
    }

    @ViewBuilder
    private var thumbnailImage: some View {
        if let thumbnail {
            Image(decorative: thumbnail, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Color.black.opacity(0.85)
                Image(systemName: "film")
                    .font(.system(size: 30))
                    .foregroundStyle(.white.opacity(0.35))
                    .offset(y: -34)
            }
        }
    }

    /// `hugsTitle` lets a long label keep its natural width while the other buttons share the remaining space.
    private func actionButton(
        _ title: String,
        icon: String,
        hugsTitle: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LakeshotTheme.accentPrimary)
                    .frame(height: 14)
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: hugsTitle, vertical: false)
            }
            .padding(.horizontal, hugsTitle ? 8 : 0)
            .frame(maxWidth: hugsTitle ? nil : .infinity)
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
