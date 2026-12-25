import AppKit
import LakeshotDesignSystem
import SwiftUI

/// Border drawn just outside a captured or recorded region, so the user sees exactly what is included.
final class RegionFrameView: NSView {
    private static let outset: CGFloat = 4
    private let color: NSColor

    private init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// - Parameter region: global AppKit screen coordinates (bottom-left origin).
    static func makePanel(around region: CGRect, color: Color = LakeshotTheme.accentPrimary) -> NSPanel {
        let panel = NSPanel(
            contentRect: region.insetBy(dx: -outset, dy: -outset),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = RegionFrameView(color: NSColor(color))
        panel.orderFrontRegardless()
        return panel
    }

    override func draw(_ dirtyRect: NSRect) {
        let lineWidth: CGFloat = 2
        let inset = Self.outset - lineWidth / 2
        // Square corners: rounded ones would curve into the region and show up in the video.
        let path = NSBezierPath(rect: bounds.insetBy(dx: inset, dy: inset))
        path.lineWidth = lineWidth
        color.setStroke()
        path.stroke()
    }
}
