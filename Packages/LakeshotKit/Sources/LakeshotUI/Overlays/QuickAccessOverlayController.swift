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

/// Non-activating bottom-left glass thumbnail overlay supporting native macOS Drag & Drop, AirDrop, OCR, Pin, and Annotation.
@MainActor
public final class QuickAccessOverlayController {
    private var panel: NSPanel?
    private var autoDismissTask: Task<Void, Never>?

    public init() {}

    public func present(
        artifact: CapturedArtifact,
        dragFileURL: URL?,
        durationSeconds: Double,
        onAction: @escaping @MainActor (QuickOverlayAction) -> Void
    ) {
        dismiss()

        let screenFrame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let panelSize = CGSize(width: 332, height: 224)
        let origin = CGPoint(x: screenFrame.minX + 20, y: screenFrame.minY + 20)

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
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let rootView = QuickAccessCardView(
            artifact: artifact,
            dragFileURL: dragFileURL,
            onHoverChanged: { [weak self] hovering in
                if hovering {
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

    private func scheduleAutoDismiss(
        seconds: Double,
        onAction: @escaping @MainActor (QuickOverlayAction) -> Void
    ) {
        autoDismissTask?.cancel()
        guard seconds > 0 else { return }
        autoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.dismiss()
            onAction(.dismiss)
        }
    }
}

private struct QuickAccessCardView: View {
    let artifact: CapturedArtifact
    let dragFileURL: URL?
    let onHoverChanged: (Bool) -> Void
    let onTrigger: (QuickOverlayAction) -> Void

    @State private var feedbackBadge: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topTrailing) {
                Image(decorative: artifact.image, scale: artifact.scaleFactor)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 308, height: 136)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                    )
                    .onDrag {
                        if let dragFileURL {
                            return NSItemProvider(object: dragFileURL as NSURL)
                        }
                        return NSItemProvider()
                    }

                HStack(spacing: 6) {
                    if let feedbackBadge {
                        Text(feedbackBadge)
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(LakeshotTheme.accentPrimary))
                    }

                    Button {
                        onTrigger(.dismiss)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.black.opacity(0.62)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
            }

            HStack(spacing: 4) {
                Text("\(artifact.pixelWidth)×\(artifact.pixelHeight)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)

                Text("· Drag to any app")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()
            }
            .padding(.horizontal, 2)

            HStack(spacing: 6) {
                miniActionButton("Copy", icon: "doc.on.doc") {
                    feedbackBadge = "Copied!"
                    onTrigger(.copy)
                }
                miniActionButton("Edit", icon: "pencil.tip.crop.circle") {
                    onTrigger(.annotate)
                }
                miniActionButton("Pin", icon: "pin.fill") {
                    onTrigger(.pin)
                }
                miniActionButton("OCR", icon: "text.viewfinder") {
                    feedbackBadge = "OCR Copied!"
                    onTrigger(.ocr)
                }
                miniActionButton("Save", icon: "square.and.arrow.down") {
                    onTrigger(.save)
                }
                miniActionButton("AirDrop", icon: "airplayaudio") {
                    onTrigger(.airDrop)
                }
            }
        }
        .padding(12)
        .lakeshotGlassCard(cornerRadius: 16)
        .onHover(perform: onHoverChanged)
    }

    private func miniActionButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 9.5, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
            )
        }
        .buttonStyle(.plain)
    }
}
