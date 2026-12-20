import AppKit
import CoreDomain
import Foundation
import LakeshotDesignSystem
import SwiftUI

/// Manages floating "Always on Top" pinned reference screenshots with scroll-opacity control and clean memory disposal.
@MainActor
public final class PinnedScreenshotManager {
    private var activePanels: [UUID: NSPanel] = [:]

    public init() {}

    public func pin(artifact: CapturedArtifact, onCopy: @escaping (CapturedArtifact) -> Void) {
        let pointWidth = max(180, min(640, CGFloat(artifact.pixelWidth) / artifact.scaleFactor))
        let aspect = CGFloat(artifact.pixelHeight) / max(1, CGFloat(artifact.pixelWidth))
        let pointHeight = pointWidth * aspect

        let screenFrame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = CGPoint(
            x: screenFrame.maxX - pointWidth - 40,
            y: screenFrame.maxY - pointHeight - 60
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
        panel.isMovableByWindowBackground = true
        panel.aspectRatio = CGSize(width: pointWidth, height: pointHeight)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = PinnedCardView(
            artifact: artifact,
            onCopy: { onCopy(artifact) },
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
    let onCopy: () -> Void
    let onOpacityChange: (Double) -> Void
    let onClose: () -> Void

    @State private var isHovered = false
    @State private var opacityLevel: Double = 1.0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Image(decorative: artifact.image, scale: artifact.scaleFactor)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(LakeshotTheme.accentPrimary.opacity(0.65), lineWidth: 1.5)
                )

            if isHovered {
                HStack(spacing: 6) {
                    Slider(value: $opacityLevel, in: 0.25...1.0)
                        .frame(width: 70)
                        .onChange(of: opacityLevel) { _, newVal in
                            onOpacityChange(newVal)
                        }

                    Button {
                        onCopy()
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.black.opacity(0.72)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        onClose()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.black.opacity(0.72)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
            }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
    }
}
