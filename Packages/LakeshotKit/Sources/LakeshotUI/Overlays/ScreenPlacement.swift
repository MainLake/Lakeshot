import AppKit
import CoreDomain

/// Single place that decides where Lakeshot windows go, so every panel fits any Mac: small scaled
/// laptops, notched displays, large external monitors and mixed multi-monitor setups.
@MainActor
enum ScreenPlacement {
    // MARK: - Screen lookup

    /// Pointer position in AppKit coordinates. Replaceable so placement can be tested without moving the real pointer.
    static var pointerLocation: () -> CGPoint = { NSEvent.mouseLocation }

    /// The display the user is working on. `NSScreen.main` is only the display of the key window.
    static func screenUnderPointer() -> NSScreen? {
        let pointer = pointerLocation()
        return NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    static func screen(withID displayID: UInt32) -> NSScreen? {
        NSScreen.screens.first { $0.lakeshotDisplayID == displayID }
    }

    static var activeVisibleFrame: CGRect {
        screenUnderPointer()?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 720)
    }

    // MARK: - Pure geometry

    /// `preferred`, shrunk to fit and centered. Coordinates are AppKit points.
    nonisolated static func centeredFrame(preferred: CGSize, in visible: CGRect, margin: CGFloat = 8) -> CGRect {
        let size = CGSize(
            width: min(preferred.width, max(1, visible.width - margin * 2)),
            height: min(preferred.height, max(1, visible.height - margin * 2))
        )
        return CGRect(
            x: (visible.midX - size.width / 2).rounded(),
            y: (visible.midY - size.height / 2).rounded(),
            width: size.width,
            height: size.height
        )
    }

    /// Moves `frame` the minimum distance needed to be inside `visible`. The top-left wins when it does not fit.
    nonisolated static func clamped(_ frame: CGRect, in visible: CGRect) -> CGRect {
        var result = frame
        result.origin.x = max(visible.minX, min(frame.minX, visible.maxX - frame.width))
        result.origin.y = min(visible.maxY - frame.height, max(frame.minY, visible.minY))
        return result
    }

    /// `size` scaled down (never up) to fit inside `bounds`, keeping its proportions.
    nonisolated static func aspectFit(_ size: CGSize, in bounds: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return bounds }
        let scale = min(1, bounds.width / size.width, bounds.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    nonisolated static func cornerOrigin(
        for corner: PreviewCornerPosition,
        panelSize: CGSize,
        in visible: CGRect,
        margin: CGFloat = 22
    ) -> CGPoint {
        let left = visible.minX + margin
        let right = visible.maxX - panelSize.width - margin
        let bottom = visible.minY + margin
        let top = visible.maxY - panelSize.height - margin
        return switch corner {
        case .bottomRight: CGPoint(x: right, y: bottom)
        case .bottomLeft: CGPoint(x: left, y: bottom)
        case .topRight: CGPoint(x: right, y: top)
        case .topLeft: CGPoint(x: left, y: top)
        }
    }

    // MARK: - Windows

    /// Sizes a titled window to its preferred content size, limited to the display the user is on, and centers it there.
    static func place(_ window: NSWindow, preferredContentSize: CGSize) {
        let preferred = window.frameRect(forContentRect: CGRect(origin: .zero, size: preferredContentSize)).size
        window.setFrame(centeredFrame(preferred: preferred, in: activeVisibleFrame), display: false)
    }

    /// Brings a panel back after its display was disconnected, rearranged or changed resolution.
    static func rescue(_ window: NSWindow) {
        guard let screen = window.screen ?? screenUnderPointer() else { return }
        let visible = screen.visibleFrame
        // A panel the user parked partly off-screen on purpose stays reachable, so leave it alone.
        let reachable = window.frame.intersection(visible)
        guard reachable.width < 60 || reachable.height < 40 else { return }
        window.setFrame(clamped(window.frame, in: visible), display: true)
    }
}

extension NSScreen {
    var lakeshotDisplayID: UInt32? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
