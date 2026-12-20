import AppKit
import CoreDomain
import Foundation
import LakeshotDesignSystem
import SwiftUI

/// Actions available on any floating Pinned Screenshot (including returning to Quick Menu or Annotation Studio).
public enum PinnedWindowAction: Sendable {
    case copy
    case save
    case editInStudio
    case returnToPreviewMenu
}

/// Manages floating "Always on Top" pinned reference screenshots.
/// Dragging anywhere on the image body repositions the window smoothly across monitors; edges resize proportionally.
@MainActor
public final class PinnedScreenshotManager {
    private var activePanels: [UUID: NSPanel] = [:]

    public init() {}

    public func pin(
        artifact: CapturedArtifact,
        onAction: @escaping @MainActor (CapturedArtifact, PinnedWindowAction) -> Void
    ) {
        let pointWidth = max(240, min(680, CGFloat(artifact.pixelWidth) / artifact.scaleFactor))
        let aspect = CGFloat(artifact.pixelHeight) / max(1, CGFloat(artifact.pixelWidth))
        let pointHeight = pointWidth * aspect

        let screenFrame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = CGPoint(
            x: screenFrame.maxX - pointWidth - 44,
            y: screenFrame.maxY - pointHeight - 64
        )

        let id = artifact.id
        let panel = NSPanel(
            contentRect: CGRect(origin: origin, size: CGSize(width: pointWidth, height: pointHeight)),
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.aspectRatio = CGSize(width: pointWidth, height: pointHeight)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = PinnedCardView(
            artifact: artifact,
            onTrigger: { [weak self] action in
                if action == .editInStudio || action == .returnToPreviewMenu {
                    self?.unpin(id: id)
                }
                onAction(artifact, action)
            },
            onOpacityChange: { [weak panel] alpha in
                panel?.alphaValue = alpha
            },
            onClose: { [weak self] in
                self?.unpin(id: id)
            }
        )

        panel.contentView = NSHostingView(rootView: view)
        panel.orderFrontRegardless()
        activePanels[id] = panel
    }

    public func unpin(id: UUID) {
        guard let panel = activePanels.removeValue(forKey: id) else { return }
        panel.contentView = nil
        panel.orderOut(nil)
        panel.close()
    }
}

private struct PinnedCardView: View {
    let artifact: CapturedArtifact
    let onTrigger: (PinnedWindowAction) -> Void
    let onOpacityChange: (Double) -> Void
    let onClose: () -> Void

    @State private var isHovered = false
    @State private var opacityLevel: Double = 1.0
    @State private var copiedFeedback = false

    var body: some View {
        ZStack(alignment: .top) {
            // Base Pinned Image + Full-Surface Native Drag Region
            ZStack {
                Image(decorative: artifact.image, scale: artifact.scaleFactor)
                    .resizable()
                    .aspectRatio(contentMode: .fit)

                // Clicking & dragging ANYWHERE on the pinned screenshot moves the window effortlessly!
                WindowDragHandleView()
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(LakeshotTheme.accentPrimary, lineWidth: 2)
            )

            // High-Contrast Solid Floating Control Bar on Hover
            if isHovered {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .help("Drag anywhere on image to move · Drag corners to resize")

                    pinnedPillButton("Menu", icon: "rectangle.bottomhalf.inset.filled") {
                        onTrigger(.returnToPreviewMenu)
                    }
                    .help("Return to Quick Preview Menu")

                    pinnedPillButton("Edit", icon: "pencil") {
                        onTrigger(.editInStudio)
                    }
                    .help("Open in Annotation Studio")

                    pinnedPillButton(copiedFeedback ? "Copied" : "Copy", icon: "doc.on.doc") {
                        copiedFeedback = true
                        onTrigger(.copy)
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.4))
                            copiedFeedback = false
                        }
                    }

                    pinnedPillButton("Save", icon: "square.and.arrow.down") {
                        onTrigger(.save)
                    }

                    Slider(value: $opacityLevel, in: 0.25...1.0)
                        .frame(width: 58)
                        .help("Adjust pinned transparency")
                        .onChange(of: opacityLevel) { _, newVal in
                            onOpacityChange(newVal)
                        }

                    Button {
                        onClose()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(LakeshotTheme.recordingRed))
                    }
                    .buttonStyle(.plain)
                    .help("Close pinned screenshot")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(LakeshotTheme.panelBackground.opacity(0.96))
                )
                .overlay(
                    Capsule().strokeBorder(Color.primary.opacity(0.20), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.30), radius: 8, x: 0, y: 4)
                .padding(8)
            }
        }
        .contextMenu {
            Button("Return to Quick Preview Menu") { onTrigger(.returnToPreviewMenu) }
            Button("Open in Annotation Editor") { onTrigger(.editInStudio) }
            Button("Copy to Clipboard") { onTrigger(.copy) }
            Button("Save File") { onTrigger(.save) }
            Divider()
            Button("Close Pinned Screenshot", role: .destructive) { onClose() }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
    }

    private func pinnedPillButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(LakeshotTheme.elevatedControlFill)
            )
            .overlay(
                Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
