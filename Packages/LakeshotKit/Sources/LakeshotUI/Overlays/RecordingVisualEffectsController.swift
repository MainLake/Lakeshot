import AppKit
import CoreDomain
import Foundation
import LakeshotDesignSystem
import QuartzCore
import SwiftUI

/// Special window title marker recognized by HardwareScreenRecorder so visual click ripples
/// and keystroke HUD pills ARE captured into recorded videos while Lakeshot control menus stay excluded.
public let kLakeshotRecordedEffectWindowTitle = "LakeshotRecordedEffectOverlay"

/// Renders live click ripple animations and a bottom Keystroke/Typing HUD during screen recordings.
@MainActor
public final class RecordingVisualEffectsController {
    private var clickOverlayPanel: NSPanel?
    private var clickCanvasView: ClickRippleCanvasView?
    private var keystrokePanel: NSPanel?
    private var keystrokeModel = KeystrokeHUDViewModel()

    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var hideKeystrokeTask: Task<Void, Never>?

    public init() {}

    public func startEffects(
        enableClickRipples: Bool,
        enableKeystrokeHUD: Bool,
        keystrokePosition: KeystrokeHUDPosition = .bottomCenter
    ) {
        stopEffects()

        if enableClickRipples {
            setupClickRippleOverlay()
        }
        if enableKeystrokeHUD {
            setupKeystrokeHUDOverlay(position: keystrokePosition)
        }
    }

    public func stopEffects() {
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        globalMouseMonitor = nil
        localMouseMonitor = nil
        globalKeyMonitor = nil
        localKeyMonitor = nil

        hideKeystrokeTask?.cancel()
        hideKeystrokeTask = nil

        clickCanvasView = nil
        clickOverlayPanel?.contentView = nil
        clickOverlayPanel?.orderOut(nil)
        clickOverlayPanel?.close()
        clickOverlayPanel = nil

        keystrokePanel?.contentView = nil
        keystrokePanel?.orderOut(nil)
        keystrokePanel?.close()
        keystrokePanel = nil
    }

    /// The display the user is working on (where recordings start), not merely the key window's screen.
    private static func screenUnderPointer() -> NSScreen? {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    // MARK: - Animated Mouse Click Ripples

    private func setupClickRippleOverlay() {
        guard let screen = Self.screenUnderPointer() else { return }

        let panel = NSPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = kLakeshotRecordedEffectWindowTitle
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let canvas = ClickRippleCanvasView(frame: CGRect(origin: .zero, size: screen.frame.size))
        panel.contentView = canvas
        panel.orderFrontRegardless()

        self.clickOverlayPanel = panel
        self.clickCanvasView = canvas

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let screenLocation = NSEvent.mouseLocation
            let isRight = event.type == .rightMouseDown
            Task { @MainActor [weak self] in
                self?.spawnRipple(atScreenPoint: screenLocation, isRightClick: isRight)
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let screenLocation = NSEvent.mouseLocation
            let isRight = event.type == .rightMouseDown
            self?.spawnRipple(atScreenPoint: screenLocation, isRightClick: isRight)
            return event
        }
    }

    private func spawnRipple(atScreenPoint pt: CGPoint, isRightClick: Bool) {
        guard let panel = clickOverlayPanel, let canvas = clickCanvasView else { return }
        let localPoint = CGPoint(
            x: pt.x - panel.frame.origin.x,
            y: pt.y - panel.frame.origin.y
        )
        canvas.triggerRipple(at: localPoint, isRightClick: isRightClick)
    }

    // MARK: - Live Keystroke & Typing Caster HUD

    private func setupKeystrokeHUDOverlay(position: KeystrokeHUDPosition) {
        guard let screen = Self.screenUnderPointer() else { return }
        let visible = screen.visibleFrame
        let hudSize = CGSize(width: 480, height: 64)
        let origin: CGPoint = switch position {
        case .bottomCenter:
            CGPoint(x: visible.midX - hudSize.width / 2, y: visible.minY + 42)
        case .bottomLeft:
            CGPoint(x: visible.minX + 28, y: visible.minY + 42)
        case .bottomRight:
            CGPoint(x: visible.maxX - hudSize.width - 28, y: visible.minY + 42)
        case .topCenter:
            CGPoint(x: visible.midX - hudSize.width / 2, y: visible.maxY - hudSize.height - 32)
        }

        keystrokeModel = KeystrokeHUDViewModel()

        let panel = NSPanel(
            contentRect: CGRect(origin: origin, size: hudSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = kLakeshotRecordedEffectWindowTitle
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Allow user to drag and reposition the Keystroke HUD banner anywhere on screen at any time!
        panel.ignoresMouseEvents = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: KeystrokeHUDPillView(model: keystrokeModel))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        self.keystrokePanel = panel

        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            let formatted = Self.formatKeyEvent(event)
            let isShortcut = formatted.isShortcut
            let text = formatted.display
            Task { @MainActor [weak self] in
                self?.recordKeystroke(text: text, isShortcut: isShortcut)
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            let formatted = Self.formatKeyEvent(event)
            self?.recordKeystroke(text: formatted.display, isShortcut: formatted.isShortcut)
            return event
        }
    }

    private func recordKeystroke(text: String, isShortcut: Bool) {
        guard !text.isEmpty, let panel = keystrokePanel else { return }

        if isShortcut || text == "⏎" || text == "⇥" || text == "⎋" {
            keystrokeModel.displayLine = text
        } else if text == "⌫" {
            if !keystrokeModel.typedBuffer.isEmpty {
                keystrokeModel.typedBuffer.removeLast()
            }
            keystrokeModel.displayLine = keystrokeModel.typedBuffer.isEmpty ? "⌫" : keystrokeModel.typedBuffer
        } else {
            keystrokeModel.typedBuffer.append(text)
            if keystrokeModel.typedBuffer.count > 34 {
                keystrokeModel.typedBuffer = String(keystrokeModel.typedBuffer.suffix(34))
            }
            keystrokeModel.displayLine = keystrokeModel.typedBuffer
        }

        if text == "⏎" {
            keystrokeModel.typedBuffer = ""
        }

        panel.alphaValue = 1.0
        hideKeystrokeTask?.cancel()
        hideKeystrokeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled, let self else { return }
            self.keystrokeModel.typedBuffer = ""
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                self.keystrokePanel?.animator().alphaValue = 0
            }, completionHandler: nil)
        }
    }

    private static func formatKeyEvent(_ event: NSEvent) -> (display: String, isShortcut: Bool) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods = ""
        if flags.contains(.control) { mods += "⌃" }
        if flags.contains(.option) { mods += "⌥" }
        if flags.contains(.shift) && (flags.contains(.command) || flags.contains(.control) || flags.contains(.option)) {
            mods += "⇧"
        }
        if flags.contains(.command) { mods += "⌘" }

        let special: String? = switch event.keyCode {
        case 36, 76: "⏎"
        case 48: "⇥"
        case 49: "␣"
        case 51: "⌫"
        case 53: "⎋"
        case 123: "←"
        case 124: "→"
        case 125: "↓"
        case 126: "↑"
        default: nil
        }

        if !mods.isEmpty {
            let keyLabel = special ?? (event.charactersIgnoringModifiers?.uppercased() ?? "")
            return ("\(mods) \(keyLabel)", true)
        }

        if let special {
            return (special == "␣" ? " " : special, special != "␣")
        }

        let chars = event.characters ?? ""
        return (chars, false)
    }
}

private final class ClickRippleCanvasView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func triggerRipple(at point: CGPoint, isRightClick: Bool) {
        guard let rootLayer = layer else { return }

        let initialRadius: CGFloat = 8
        let finalRadius: CGFloat = 34
        let ringColor = isRightClick
            ? NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.14, alpha: 0.95)
            : NSColor(calibratedRed: 0.14, green: 0.62, blue: 1.0, alpha: 0.95)

        let shape = CAShapeLayer()
        shape.bounds = CGRect(x: 0, y: 0, width: finalRadius * 2, height: finalRadius * 2)
        shape.position = point
        shape.fillColor = ringColor.withAlphaComponent(0.18).cgColor
        shape.strokeColor = ringColor.cgColor
        shape.lineWidth = 3.0

        let startRect = CGRect(
            x: finalRadius - initialRadius,
            y: finalRadius - initialRadius,
            width: initialRadius * 2,
            height: initialRadius * 2
        )
        let endRect = CGRect(x: 0, y: 0, width: finalRadius * 2, height: finalRadius * 2)
        let startPath = CGPath(ellipseIn: startRect, transform: nil)
        let endPath = CGPath(ellipseIn: endRect, transform: nil)
        shape.path = startPath

        rootLayer.addSublayer(shape)

        CATransaction.begin()
        CATransaction.setCompletionBlock {
            shape.removeFromSuperlayer()
        }

        let pathAnim = CABasicAnimation(keyPath: "path")
        pathAnim.fromValue = startPath
        pathAnim.toValue = endPath

        let fadeAnim = CABasicAnimation(keyPath: "opacity")
        fadeAnim.fromValue = 1.0
        fadeAnim.toValue = 0.0

        let widthAnim = CABasicAnimation(keyPath: "lineWidth")
        widthAnim.fromValue = 3.5
        widthAnim.toValue = 1.0

        let group = CAAnimationGroup()
        group.animations = [pathAnim, fadeAnim, widthAnim]
        group.duration = 0.42
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false

        shape.add(group, forKey: "ripple")
        CATransaction.commit()
    }
}

@MainActor
@Observable
private final class KeystrokeHUDViewModel {
    var typedBuffer: String = ""
    var displayLine: String = ""
}

private struct KeystrokeHUDPillView: View {
    let model: KeystrokeHUDViewModel

    var body: some View {
        ZStack {
            HStack(spacing: 10) {
                Image(systemName: "keyboard.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(LakeshotTheme.accentSecondary)

                Text(model.displayLine)
                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 11)
            .background(
                Capsule()
                    .fill(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.95))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.26), lineWidth: 1.2)
            )
            .shadow(color: .black.opacity(0.45), radius: 14, x: 0, y: 6)

            WindowDragHandleView()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
