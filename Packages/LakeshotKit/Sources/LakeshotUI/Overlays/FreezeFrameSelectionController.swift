import AppKit
import CoreDomain
import CoreGraphics
import Foundation

/// Outcome returned when the user completes or cancels interactive freeze-frame selection.
public enum SelectionOverlayResult: Sendable {
    case area(CGRect)
    case singleWindow(UInt32)
    case multipleWindows([UInt32])
    case cancelled
}

/// Pure AppKit borderless NSPanel delivering instant 120Hz crosshair, pixel loupe, and single/multi-window selection
/// over a frozen display texture, with immediate memory release upon dismissal.
@MainActor
public final class FreezeFrameSelectionController {
    private var panel: KeyableSelectionPanel?
    private var selectionView: FreezeFrameCanvasView?

    public init() {}

    public func present(
        snapshot: FrozenDisplaySnapshot,
        initialMode: CaptureMode,
        completion: @escaping @MainActor (SelectionOverlayResult) -> Void
    ) {
        dismiss()

        let panel = KeyableSelectionPanel(
            contentRect: snapshot.displayFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver
        panel.isOpaque = true
        panel.hasShadow = false
        panel.backgroundColor = .black
        panel.ignoresMouseEvents = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let canvas = FreezeFrameCanvasView(
            frame: CGRect(origin: .zero, size: snapshot.displayFrame.size),
            snapshot: snapshot,
            initialMode: initialMode
        ) { [weak self] result in
            self?.dismiss()
            NSCursor.arrow.set()
            completion(result)
        }

        panel.contentView = canvas
        self.panel = panel
        self.selectionView = canvas

        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeFirstResponder(canvas)
    }

    public func dismiss() {
        selectionView?.teardown()
        selectionView = nil
        panel?.contentView = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }
}

private final class KeyableSelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class FreezeFrameCanvasView: NSView {
    private var snapshot: FrozenDisplaySnapshot?
    private var mode: CaptureMode
    private let onFinish: @MainActor (SelectionOverlayResult) -> Void

    private var cursorPoint: CGPoint = .zero
    private var dragStartPoint: CGPoint?
    private var currentSelectionRect: CGRect?
    private var hoveredWindow: WindowDescriptor?
    private var selectedWindowIDs: [UInt32] = []
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(
        frame: CGRect,
        snapshot: FrozenDisplaySnapshot,
        initialMode: CaptureMode,
        onFinish: @escaping @MainActor (SelectionOverlayResult) -> Void
    ) {
        self.snapshot = snapshot
        self.mode = (initialMode == .singleWindow || initialMode == .multiWindow) ? initialMode : .area
        self.onFinish = onFinish
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func teardown() {
        snapshot = nil
        hoveredWindow = nil
        selectedWindowIDs.removeAll()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.crosshair.set()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // Escape
            onFinish(.cancelled)
        case 18: // Key '1' -> Area
            mode = .area
            needsDisplay = true
        case 19: // Key '2' -> Single Window
            mode = .singleWindow
            updateHoveredWindow(at: cursorPoint)
            needsDisplay = true
        case 20: // Key '3' -> Multi-Window
            mode = .multiWindow
            updateHoveredWindow(at: cursorPoint)
            needsDisplay = true
        case 36, 76: // Return / Enter -> Confirm Multi-Window selection
            if mode == .multiWindow, !selectedWindowIDs.isEmpty {
                onFinish(.multipleWindows(selectedWindowIDs))
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        cursorPoint = convert(event.locationInWindow, from: nil)
        if mode == .singleWindow || mode == .multiWindow {
            updateHoveredWindow(at: cursorPoint)
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        cursorPoint = pt

        // Check top HUD mode bar clicks
        if let switchedMode = hitTestTopBar(at: pt) {
            if switchedMode == .multiWindow && mode == .multiWindow && !selectedWindowIDs.isEmpty && pt.x > bounds.midX + 120 {
                onFinish(.multipleWindows(selectedWindowIDs))
                return
            }
            mode = switchedMode
            updateHoveredWindow(at: pt)
            needsDisplay = true
            return
        }

        switch mode {
        case .area:
            dragStartPoint = pt
            currentSelectionRect = CGRect(origin: pt, size: .zero)
        case .singleWindow:
            updateHoveredWindow(at: pt)
            if let win = hoveredWindow {
                onFinish(.singleWindow(win.id))
            }
        case .multiWindow:
            updateHoveredWindow(at: pt)
            if let win = hoveredWindow {
                if let idx = selectedWindowIDs.firstIndex(of: win.id) {
                    selectedWindowIDs.remove(at: idx)
                } else {
                    selectedWindowIDs.append(win.id)
                }
                needsDisplay = true
            }
        default:
            break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode == .area, let start = dragStartPoint else { return }
        let pt = convert(event.locationInWindow, from: nil)
        cursorPoint = pt
        currentSelectionRect = CGRect(
            x: min(start.x, pt.x),
            y: min(start.y, pt.y),
            width: abs(pt.x - start.x),
            height: abs(pt.y - start.y)
        )
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard mode == .area, let rect = currentSelectionRect else { return }
        dragStartPoint = nil
        if rect.width >= 6 && rect.height >= 6 {
            onFinish(.area(rect))
        } else {
            currentSelectionRect = nil
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              let snapshot else { return }

        // 1. Draw frozen Retina display texture (flipped cleanly so top-left is 0,0)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(snapshot.image, in: bounds)
        ctx.restoreGState()

        // 2. Subtle dimmed backdrop
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.30).cgColor)
        ctx.fill(bounds)

        // 3. Mode-specific crisp highlight region
        switch mode {
        case .area:
            if let sel = currentSelectionRect, sel.width > 1, sel.height > 1 {
                drawClearCutout(rect: sel, in: ctx, snapshot: snapshot)
                drawSelectionBorderAndBadge(rect: sel, scaleFactor: snapshot.scaleFactor, in: ctx)
            } else {
                drawCrosshairGuides(at: cursorPoint, in: ctx)
            }
            drawPixelMagnifierLoupe(at: cursorPoint, snapshot: snapshot, in: ctx)

        case .singleWindow:
            if let win = hoveredWindow {
                drawClearCutout(rect: win.frame, in: ctx, snapshot: snapshot)
                drawWindowHighlight(win, badgeIndex: nil, in: ctx)
            }

        case .multiWindow:
            for (index, id) in selectedWindowIDs.enumerated() {
                if let win = snapshot.visibleWindows.first(where: { $0.id == id }) {
                    drawClearCutout(rect: win.frame, in: ctx, snapshot: snapshot)
                    drawWindowHighlight(win, badgeIndex: index + 1, in: ctx)
                }
            }
            if let hovered = hoveredWindow, !selectedWindowIDs.contains(hovered.id) {
                drawWindowHighlight(hovered, badgeIndex: nil, in: ctx)
            }

        default:
            break
        }

        // 4. Floating top instruction HUD bar
        drawTopModeHUD(in: ctx)
    }

    private func drawClearCutout(rect: CGRect, in ctx: CGContext, snapshot: FrozenDisplaySnapshot) {
        let clamped = rect.intersection(bounds)
        guard !clamped.isEmpty else { return }
        ctx.saveGState()
        ctx.clip(to: clamped)
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(snapshot.image, in: bounds)
        ctx.restoreGState()
    }

    private func drawSelectionBorderAndBadge(rect: CGRect, scaleFactor: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(NSColor(calibratedRed: 0.16, green: 0.58, blue: 1.0, alpha: 1.0).cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(rect)

        let pxW = Int((rect.width * scaleFactor).rounded())
        let pxH = Int((rect.height * scaleFactor).rounded())
        let label = "\(pxW) × \(pxH) px"
        drawPillLabel(
            label,
            at: CGPoint(x: rect.minX, y: max(8, rect.minY - 28)),
            backgroundColor: NSColor.black.withAlphaComponent(0.82),
            in: ctx
        )
        ctx.restoreGState()
    }

    private func drawCrosshairGuides(at pt: CGPoint, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.42).cgColor)
        ctx.setLineWidth(0.8)
        ctx.move(to: CGPoint(x: pt.x, y: 0))
        ctx.addLine(to: CGPoint(x: pt.x, y: bounds.height))
        ctx.move(to: CGPoint(x: 0, y: pt.y))
        ctx.addLine(to: CGPoint(x: bounds.width, y: pt.y))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawPixelMagnifierLoupe(at pt: CGPoint, snapshot: FrozenDisplaySnapshot, in ctx: CGContext) {
        let loupeDiameter: CGFloat = 116
        let offset: CGFloat = 22
        var loupeX = pt.x + offset
        var loupeY = pt.y + offset
        if loupeX + loupeDiameter + 16 > bounds.width { loupeX = pt.x - loupeDiameter - offset }
        if loupeY + loupeDiameter + 34 > bounds.height { loupeY = pt.y - loupeDiameter - offset - 26 }

        let loupeRect = CGRect(x: loupeX, y: loupeY, width: loupeDiameter, height: loupeDiameter)
        let scale = snapshot.scaleFactor
        let samplePixelRadius: CGFloat = 14
        let srcRect = CGRect(
            x: (pt.x * scale) - samplePixelRadius,
            y: (pt.y * scale) - samplePixelRadius,
            width: samplePixelRadius * 2,
            height: samplePixelRadius * 2
        )

        guard let cropped = snapshot.image.cropping(to: srcRect) else { return }

        ctx.saveGState()
        let circlePath = CGPath(ellipseIn: loupeRect, transform: nil)
        ctx.addPath(circlePath)
        ctx.clip()

        ctx.interpolationQuality = .none
        ctx.translateBy(x: loupeRect.minX, y: loupeRect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(cropped, in: CGRect(origin: .zero, size: loupeRect.size))
        ctx.restoreGState()

        // Crosshair inside loupe + crisp ring border
        ctx.saveGState()
        ctx.setStrokeColor(NSColor(calibratedRed: 0.22, green: 0.68, blue: 1.0, alpha: 0.9).cgColor)
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: loupeRect.midX, y: loupeRect.minY + 8))
        ctx.addLine(to: CGPoint(x: loupeRect.midX, y: loupeRect.maxY - 8))
        ctx.move(to: CGPoint(x: loupeRect.minX + 8, y: loupeRect.midY))
        ctx.addLine(to: CGPoint(x: loupeRect.maxX - 8, y: loupeRect.midY))
        ctx.strokePath()

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
        ctx.setLineWidth(2.5)
        ctx.strokeEllipse(in: loupeRect)

        let coordText = "X:\(Int(pt.x * scale))  Y:\(Int(pt.y * scale))"
        drawPillLabel(
            coordText,
            at: CGPoint(x: loupeRect.minX + 6, y: loupeRect.maxY + 6),
            backgroundColor: NSColor.black.withAlphaComponent(0.84),
            in: ctx
        )
        ctx.restoreGState()
    }

    private func drawWindowHighlight(_ window: WindowDescriptor, badgeIndex: Int?, in ctx: CGContext) {
        ctx.saveGState()
        let accent = badgeIndex != nil
            ? NSColor(calibratedRed: 0.16, green: 0.82, blue: 0.50, alpha: 1.0)
            : NSColor(calibratedRed: 0.16, green: 0.58, blue: 1.0, alpha: 1.0)

        let rounded = CGPath(roundedRect: window.frame, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.setStrokeColor(accent.cgColor)
        ctx.setLineWidth(3.0)
        ctx.addPath(rounded)
        ctx.strokePath()

        let prefix = badgeIndex.map { "#\($0) · " } ?? ""
        let titleSuffix = window.title.isEmpty ? "" : " — \(window.title)"
        let label = "\(prefix)\(window.ownerName)\(titleSuffix)"
        drawPillLabel(
            String(label.prefix(56)),
            at: CGPoint(x: window.frame.minX + 10, y: max(10, window.frame.minY + 10)),
            backgroundColor: accent.withAlphaComponent(0.92),
            in: ctx
        )
        ctx.restoreGState()
    }

    private func drawTopModeHUD(in ctx: CGContext) {
        let hudWidth: CGFloat = mode == .multiWindow && !selectedWindowIDs.isEmpty ? 560 : 440
        let hudRect = CGRect(x: bounds.midX - hudWidth / 2, y: 22, width: hudWidth, height: 38)

        ctx.saveGState()
        let bgPath = CGPath(roundedRect: hudRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.80).cgColor)
        ctx.addPath(bgPath)
        ctx.fillPath()

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(bgPath)
        ctx.strokePath()

        let hint: String = switch mode {
        case .area:
            "[1] Area (Active)   ·   [2] Window   ·   [3] Multi-Window   ·   ESC Cancel"
        case .singleWindow:
            "[1] Area   ·   [2] Window (Click Window)   ·   [3] Multi-Window   ·   ESC"
        case .multiWindow:
            selectedWindowIDs.isEmpty
                ? "[1] Area   ·   [2] Window   ·   [3] Multi-Window (Click Windows)"
                : "[3] Selected \(selectedWindowIDs.count) Windows — Press ENTER or Click Here to Capture"
        default:
            ""
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let str = NSAttributedString(string: hint, attributes: attrs)
        let size = str.size()
        str.draw(at: CGPoint(x: hudRect.midX - size.width / 2, y: hudRect.midY - size.height / 2))
        ctx.restoreGState()
    }

    private func hitTestTopBar(at pt: CGPoint) -> CaptureMode? {
        let hudRect = CGRect(x: bounds.midX - 280, y: 22, width: 560, height: 38)
        guard hudRect.contains(pt) else { return nil }
        let relX = pt.x - hudRect.minX
        if relX < 130 { return .area }
        if relX < 260 { return .singleWindow }
        return .multiWindow
    }

    private func drawPillLabel(_ text: String, at origin: CGPoint, backgroundColor: NSColor, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let textSize = attrStr.size()
        let pillRect = CGRect(
            x: origin.x,
            y: origin.y,
            width: textSize.width + 16,
            height: textSize.height + 8
        )
        let path = CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.setFillColor(backgroundColor.cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        attrStr.draw(at: CGPoint(x: pillRect.minX + 8, y: pillRect.minY + 4))
    }

    private func updateHoveredWindow(at point: CGPoint) {
        hoveredWindow = snapshot?.visibleWindows.first(where: { $0.frame.contains(point) })
    }
}
