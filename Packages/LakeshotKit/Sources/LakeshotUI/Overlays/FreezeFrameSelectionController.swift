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

/// Pure AppKit borderless panels (one per display) delivering instant crosshair, pixel loupe, and
/// single/multi-window selection over frozen display textures, with immediate memory release upon dismissal.
@MainActor
public final class FreezeFrameSelectionController {
    public static let allModes: [CaptureMode] = [.area, .singleWindow, .multiWindow]

    private var panels: [KeyableSelectionPanel] = []
    private var session: SelectionSession?

    public init() {}

    /// - Parameters:
    ///   - snapshots: one per display, the active display first. The selection can be made on any of them.
    ///   - allowedModes: modes the caller can handle; the others are not offered.
    ///   - completion: receives the result and the snapshot of the display where it was made.
    public func present(
        snapshots: [FrozenDisplaySnapshot],
        initialMode: CaptureMode,
        allowedModes: [CaptureMode] = FreezeFrameSelectionController.allModes,
        completion: @escaping @MainActor (SelectionOverlayResult, FrozenDisplaySnapshot) -> Void
    ) {
        dismiss()
        guard !snapshots.isEmpty else { return }

        let session = SelectionSession(
            mode: allowedModes.contains(initialMode) ? initialMode : (allowedModes.first ?? .area),
            allowedModes: allowedModes
        ) { [weak self] result, snapshot in
            self?.dismiss()
            NSCursor.arrow.set()
            completion(result, snapshot)
        }
        self.session = session

        for snapshot in snapshots {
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
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            let bounds = CGRect(origin: .zero, size: snapshot.displayFrame.size)
            // The frozen image lives in its own layer, so moving the pointer never redraws it (matters on 4K-6K displays).
            let backdrop = NSView(frame: bounds)
            backdrop.wantsLayer = true
            backdrop.layer?.contents = snapshot.image
            backdrop.layer?.contentsGravity = .resize

            let canvas = FreezeFrameCanvasView(
                frame: bounds,
                snapshot: snapshot,
                session: session,
                topInset: ScreenPlacement.screen(withID: snapshot.displayID)?.safeAreaInsets.top ?? 0
            )
            canvas.autoresizingMask = [.width, .height]
            backdrop.addSubview(canvas)
            panel.contentView = backdrop
            panel.setFrame(snapshot.displayFrame, display: false)
            session.canvases.append(canvas)
            panels.append(panel)
        }

        for panel in panels.dropFirst() { panel.orderFrontRegardless() }
        panels.first?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        for (panel, canvas) in zip(panels, session.canvases) { panel.makeFirstResponder(canvas) }
    }

    public func dismiss() {
        session?.canvases.forEach { $0.teardown() }
        session = nil
        for panel in panels {
            panel.contentView?.layer?.contents = nil
            panel.contentView = nil
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
    }
}

private final class KeyableSelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Selection state shared by the overlays of every display.
@MainActor
private final class SelectionSession {
    private(set) var mode: CaptureMode
    let allowedModes: [CaptureMode]
    var selectedWindowIDs: [UInt32] = [] { didSet { redraw() } }
    var canvases: [FreezeFrameCanvasView] = []
    let finish: @MainActor (SelectionOverlayResult, FrozenDisplaySnapshot) -> Void

    init(
        mode: CaptureMode,
        allowedModes: [CaptureMode],
        finish: @escaping @MainActor (SelectionOverlayResult, FrozenDisplaySnapshot) -> Void
    ) {
        self.mode = mode
        self.allowedModes = allowedModes
        self.finish = finish
    }

    func switchMode(to newMode: CaptureMode) {
        guard allowedModes.contains(newMode) else { return }
        mode = newMode
        canvases.forEach { $0.modeDidChange() }
        redraw()
    }

    func redraw() {
        canvases.forEach { $0.needsDisplay = true }
    }
}

/// Layout of the mode bar. Drawing and hit testing use the same rectangles.
@MainActor
struct SelectionHUDLayout {
    enum Action: Equatable {
        case mode(CaptureMode)
        case confirm
        case cancel
    }

    struct Segment {
        let action: Action
        let title: String
        let rect: CGRect
    }

    static let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
    let bar: CGRect
    let segments: [Segment]

    init(mode: CaptureMode, allowedModes: [CaptureMode], selectedCount: Int, bounds: CGRect, topInset: CGFloat) {
        var entries: [(Action, String)] = []
        for (index, candidate) in FreezeFrameSelectionController.allModes.enumerated() where allowedModes.contains(candidate) {
            let name = switch candidate {
            case .singleWindow: "Window"
            case .multiWindow: "Multi-Window"
            default: "Area"
            }
            entries.append((.mode(candidate), allowedModes.count > 1 ? "\(index + 1)  \(name)" : "Drag to select an area"))
        }
        if mode == .multiWindow, selectedCount > 0 {
            entries.append((.confirm, "↩  Confirm \(selectedCount)"))
        }
        entries.append((.cancel, "esc  Cancel"))

        let height: CGFloat = 38
        let inset: CGFloat = 5
        let widths = entries.map { ceil(($0.1 as NSString).size(withAttributes: [.font: Self.font]).width) + 24 }
        let width = widths.reduce(0, +) + inset * 2
        // Below the notch, where the camera housing would hide it.
        let bar = CGRect(x: (bounds.midX - width / 2).rounded(), y: max(22, topInset + 10), width: width, height: height)
        var x = bar.minX + inset
        self.bar = bar
        self.segments = zip(entries, widths).map { entry, segmentWidth in
            defer { x += segmentWidth }
            return Segment(
                action: entry.0,
                title: entry.1,
                rect: CGRect(x: x, y: bar.minY + inset, width: segmentWidth, height: height - inset * 2)
            )
        }
    }

    func action(at point: CGPoint) -> Action? {
        segments.first { $0.rect.contains(point) }?.action
    }
}

private final class FreezeFrameCanvasView: NSView {
    private var snapshot: FrozenDisplaySnapshot?
    private weak var session: SelectionSession?
    private let topInset: CGFloat

    /// Nil while the pointer is on another display.
    private var cursorPoint: CGPoint?
    private var dragStartPoint: CGPoint?
    private var currentSelectionRect: CGRect?
    private var hoveredWindow: WindowDescriptor?
    private var trackingArea: NSTrackingArea?

    private var mode: CaptureMode { session?.mode ?? .area }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(frame: CGRect, snapshot: FrozenDisplaySnapshot, session: SelectionSession, topInset: CGFloat) {
        self.snapshot = snapshot
        self.session = session
        self.topInset = topInset
        super.init(frame: frame)
        wantsLayer = true
        // Start at the real pointer position instead of the corner of the display.
        let pointer = ScreenPlacement.pointerLocation()
        if NSMouseInRect(pointer, snapshot.displayFrame, false) {
            cursorPoint = CGPoint(x: pointer.x - snapshot.displayFrame.minX, y: snapshot.displayFrame.maxY - pointer.y)
            modeDidChange()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func teardown() {
        snapshot = nil
        hoveredWindow = nil
    }

    func modeDidChange() {
        dragStartPoint = nil
        currentSelectionRect = nil
        updateHoveredWindow()
    }

    private func finish(_ result: SelectionOverlayResult) {
        guard let snapshot else { return }
        session?.finish(result, snapshot)
    }

    private func confirmMultiWindow() {
        guard mode == .multiWindow, let ids = session?.selectedWindowIDs, !ids.isEmpty else { return }
        finish(.multipleWindows(ids))
    }

    private var hud: SelectionHUDLayout {
        SelectionHUDLayout(
            mode: mode,
            allowedModes: session?.allowedModes ?? [],
            selectedCount: session?.selectedWindowIDs.count ?? 0,
            bounds: bounds,
            topInset: topInset
        )
    }

    /// Event location limited to this display: drags can continue past its edges.
    private func localPoint(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(0, point.x), bounds.width), y: min(max(0, point.y), bounds.height))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.crosshair.set()
    }

    override func mouseEntered(with event: NSEvent) {
        // Keyboard shortcuts follow the pointer to its display.
        window?.makeKey()
        cursorPoint = localPoint(event)
        updateHoveredWindow()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        guard dragStartPoint == nil else { return }
        cursorPoint = nil
        hoveredWindow = nil
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // Escape
            finish(.cancelled)
        case 18, 83: // Key '1' -> Area
            session?.switchMode(to: .area)
        case 19, 84: // Key '2' -> Single Window
            session?.switchMode(to: .singleWindow)
        case 20, 85: // Key '3' -> Multi-Window
            session?.switchMode(to: .multiWindow)
        case 36, 76: // Return / Enter -> Confirm Multi-Window selection
            confirmMultiWindow()
        default:
            break
        }
    }

    override func mouseMoved(with event: NSEvent) {
        cursorPoint = localPoint(event)
        updateHoveredWindow()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let pt = localPoint(event)
        cursorPoint = pt

        let hud = hud
        if hud.bar.contains(pt) {
            switch hud.action(at: pt) {
            case .mode(let newMode): session?.switchMode(to: newMode)
            case .confirm: confirmMultiWindow()
            case .cancel: finish(.cancelled)
            case nil: break
            }
            return
        }

        updateHoveredWindow()
        switch mode {
        case .singleWindow:
            if let win = hoveredWindow {
                finish(.singleWindow(win.id))
            }
        case .multiWindow:
            guard let win = hoveredWindow, let session else { return }
            if let idx = session.selectedWindowIDs.firstIndex(of: win.id) {
                session.selectedWindowIDs.remove(at: idx)
            } else {
                session.selectedWindowIDs.append(win.id)
            }
        default:
            dragStartPoint = pt
            currentSelectionRect = CGRect(origin: pt, size: .zero)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStartPoint else { return }
        let pt = localPoint(event)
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
        guard dragStartPoint != nil, let rect = currentSelectionRect else { return }
        dragStartPoint = nil
        if rect.width >= 6 && rect.height >= 6 {
            finish(.area(rect))
        } else {
            currentSelectionRect = nil
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              let snapshot else { return }

        // 1. Dim the frozen display underneath. Cutouts below erase the dimming.
        ctx.clear(bounds)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.30).cgColor)
        ctx.fill(bounds)

        // 2. Mode-specific crisp highlight region
        switch mode {
        case .singleWindow:
            if let win = hoveredWindow {
                drawClearCutout(rect: win.frame, in: ctx)
                drawWindowHighlight(win, badgeIndex: nil, in: ctx)
            }

        case .multiWindow:
            let selected = session?.selectedWindowIDs ?? []
            for (index, id) in selected.enumerated() {
                if let win = snapshot.visibleWindows.first(where: { $0.id == id }) {
                    drawClearCutout(rect: win.frame, in: ctx)
                    drawWindowHighlight(win, badgeIndex: index + 1, in: ctx)
                }
            }
            if let hovered = hoveredWindow, !selected.contains(hovered.id) {
                drawWindowHighlight(hovered, badgeIndex: nil, in: ctx)
            }

        default:
            if let sel = currentSelectionRect, sel.width > 1, sel.height > 1 {
                drawClearCutout(rect: sel, in: ctx)
                drawSelectionBorderAndBadge(rect: sel, scaleFactor: snapshot.scaleFactor, in: ctx)
            } else if let cursorPoint {
                drawCrosshairGuides(at: cursorPoint, in: ctx)
            }
            if let cursorPoint {
                drawPixelMagnifierLoupe(at: cursorPoint, snapshot: snapshot, in: ctx)
            }
        }

        // 3. Mode bar, out of the way while dragging a selection
        if dragStartPoint == nil {
            drawTopModeHUD(in: ctx)
        }
    }

    private func drawClearCutout(rect: CGRect, in ctx: CGContext) {
        let clamped = rect.intersection(bounds)
        guard !clamped.isEmpty else { return }
        ctx.clear(clamped)
    }

    private func drawSelectionBorderAndBadge(rect: CGRect, scaleFactor: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(NSColor(calibratedRed: 0.16, green: 0.58, blue: 1.0, alpha: 1.0).cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(rect)

        // Same outward rounding as the crop, so the label matches the saved file.
        let pixels = CGRect(
            x: rect.minX * scaleFactor, y: rect.minY * scaleFactor,
            width: rect.width * scaleFactor, height: rect.height * scaleFactor
        ).integral
        drawPillLabel(
            "\(Int(pixels.width)) × \(Int(pixels.height)) px",
            at: CGPoint(x: rect.minX, y: max(topInset + 8, rect.minY - 28)),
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

        // Near an edge only part of the sample exists; draw that part in place instead of stretching it.
        let available = srcRect.integral.intersection(
            CGRect(x: 0, y: 0, width: snapshot.image.width, height: snapshot.image.height)
        )
        guard !available.isEmpty, let cropped = snapshot.image.cropping(to: available) else { return }
        let zoom = loupeDiameter / srcRect.width

        ctx.saveGState()
        let circlePath = CGPath(ellipseIn: loupeRect, transform: nil)
        ctx.addPath(circlePath)
        ctx.clip()
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(loupeRect)

        ctx.interpolationQuality = .none
        ctx.translateBy(x: loupeRect.minX, y: loupeRect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(cropped, in: CGRect(
            x: (available.minX - srcRect.minX) * zoom,
            y: (srcRect.maxY - available.maxY) * zoom,
            width: available.width * zoom,
            height: available.height * zoom
        ))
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
            at: CGPoint(x: window.frame.minX + 10, y: max(topInset + 10, window.frame.minY + 10)),
            backgroundColor: accent.withAlphaComponent(0.92),
            in: ctx
        )
        ctx.restoreGState()
    }

    private func drawTopModeHUD(in ctx: CGContext) {
        let hud = hud
        ctx.saveGState()
        let bgPath = CGPath(roundedRect: hud.bar, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.80).cgColor)
        ctx.addPath(bgPath)
        ctx.fillPath()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(bgPath)
        ctx.strokePath()

        for segment in hud.segments {
            let fill: NSColor? = switch segment.action {
            case .mode(let segmentMode) where segmentMode == mode && hud.segments.count > 2:
                NSColor(calibratedRed: 0.16, green: 0.58, blue: 1.0, alpha: 0.9)
            case .confirm:
                NSColor(calibratedRed: 0.10, green: 0.62, blue: 0.38, alpha: 1.0)
            default:
                nil
            }
            if let fill {
                ctx.setFillColor(fill.cgColor)
                ctx.addPath(CGPath(roundedRect: segment.rect, cornerWidth: 8, cornerHeight: 8, transform: nil))
                ctx.fillPath()
            }
            let title = NSAttributedString(string: segment.title, attributes: [
                .font: SelectionHUDLayout.font,
                .foregroundColor: NSColor.white
            ])
            let size = title.size()
            title.draw(at: CGPoint(x: segment.rect.midX - size.width / 2, y: segment.rect.midY - size.height / 2))
        }
        ctx.restoreGState()
    }

    private func drawPillLabel(_ text: String, at origin: CGPoint, backgroundColor: NSColor, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let textSize = attrStr.size()
        let pillSize = CGSize(width: textSize.width + 16, height: textSize.height + 8)
        let pillRect = CGRect(
            x: max(4, min(origin.x, bounds.width - pillSize.width - 4)),
            y: max(4, min(origin.y, bounds.height - pillSize.height - 4)),
            width: pillSize.width,
            height: pillSize.height
        )
        let path = CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.setFillColor(backgroundColor.cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        attrStr.draw(at: CGPoint(x: pillRect.minX + 8, y: pillRect.minY + 4))
    }

    private func updateHoveredWindow() {
        guard let cursorPoint, mode == .singleWindow || mode == .multiWindow else {
            hoveredWindow = nil
            return
        }
        hoveredWindow = snapshot?.visibleWindows.first(where: { $0.frame.contains(cursorPoint) })
    }
}
