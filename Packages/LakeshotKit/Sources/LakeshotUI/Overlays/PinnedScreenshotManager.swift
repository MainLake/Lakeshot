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
    private static let minimumSize = CGSize(width: 240, height: 60)
    private var activePanels: [UUID: NSPanel] = [:]

    public init() {}

    public func pin(
        artifact: CapturedArtifact,
        onAction: @escaping @MainActor (CapturedArtifact, PinnedWindowAction) -> Void
    ) {
        unpin(id: artifact.id)

        // Natural size, reduced so tall scrolling captures and 5K images still fit on a small display.
        let visible = ScreenPlacement.activeVisibleFrame
        let scale = max(1, artifact.scaleFactor)
        let fitted = ScreenPlacement.aspectFit(
            CGSize(width: CGFloat(artifact.pixelWidth) / scale, height: CGFloat(artifact.pixelHeight) / scale),
            in: CGSize(width: min(680, visible.width * 0.6), height: visible.height * 0.75)
        )
        // Tiny or very narrow captures keep room for the controls.
        let size = CGSize(width: max(Self.minimumSize.width, fitted.width), height: max(Self.minimumSize.height, fitted.height))
        let cascade = CGFloat(activePanels.count % 8) * 26
        let frame = ScreenPlacement.clamped(
            CGRect(
                origin: CGPoint(x: visible.maxX - size.width - 44 - cascade, y: visible.maxY - size.height - 44 - cascade),
                size: size
            ),
            in: visible
        )

        let id = artifact.id
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.aspectRatio = size
        panel.contentMinSize = CGSize(width: Self.minimumSize.width, height: Self.minimumSize.width * size.height / size.width)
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

        let hostingView = NSHostingView(rootView: view)
        // The panel owns its size; the hover controls must never resize it.
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        panel.orderFrontRegardless()
        activePanels[id] = panel
    }

    /// Keeps every pin reachable after a display is disconnected or changes resolution.
    public func screenConfigurationDidChange() {
        activePanels.values.forEach(ScreenPlacement.rescue)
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
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(LakeshotTheme.accentPrimary, lineWidth: 2)
                    )

                // Clicking & dragging ANYWHERE on the pinned screenshot moves the window effortlessly!
                WindowDragHandleView()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // High-Contrast Solid Floating Control Bar on Hover
            if isHovered {
                ViewThatFits(in: .horizontal) {
                    controlBar(compact: false)
                    controlBar(compact: true)
                }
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

    private func controlBar(compact: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(.secondary)
                .help("Drag anywhere on image to move · Drag corners to resize")

            pinnedPillButton("Menu", compact: compact, icon: "rectangle.bottomhalf.inset.filled") {
                onTrigger(.returnToPreviewMenu)
            }
            .help("Return to Quick Preview Menu")

            pinnedPillButton("Edit", compact: compact, icon: "pencil") {
                onTrigger(.editInStudio)
            }
            .help("Open in Annotation Studio")

            pinnedPillButton(copiedFeedback ? "Copied" : "Copy", compact: compact, icon: "doc.on.doc") {
                copiedFeedback = true
                onTrigger(.copy)
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.4))
                    copiedFeedback = false
                }
            }

            pinnedPillButton("Save", compact: compact, icon: "square.and.arrow.down") {
                onTrigger(.save)
            }

            if !compact {
                Slider(value: $opacityLevel, in: 0.25...1.0)
                    .frame(width: 58)
                    .help("Adjust pinned transparency")
                    .onChange(of: opacityLevel) { _, newVal in
                        onOpacityChange(newVal)
                    }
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

    private func pinnedPillButton(_ title: String, compact: Bool, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                if !compact {
                    Text(title)
                        .font(.system(size: 10.5, weight: .semibold))
                }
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
        .accessibilityLabel(title)
    }
}
