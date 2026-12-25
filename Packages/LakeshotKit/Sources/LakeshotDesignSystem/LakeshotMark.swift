import AppKit
import SwiftUI

/// The Lakeshot symbol: a sun setting over a lake, inside the corners of a viewfinder.
/// Drawn on a 24 × 24 grid with the origin at the top left. The app icon uses the same paths.
public struct LakeshotMark: Shape {
    public static let gridSize: CGFloat = 24

    public init() {}

    public func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let transform = CGAffineTransform(
            translationX: rect.midX - side / 2,
            y: rect.midY - side / 2
        ).scaledBy(x: side / Self.gridSize, y: side / Self.gridSize)

        var path = Path()
        path.addPath(Path(Self.viewfinder), transform: transform)
        path.addPath(Path(Self.sun), transform: transform)
        path.addPath(Path(Self.water), transform: transform)
        return path
    }

    /// Four rounded corners.
    public static var viewfinder: CGPath {
        let near: CGFloat = 2.5, far = gridSize - near, arm: CGFloat = 5.2, radius: CGFloat = 3.2
        let path = CGMutablePath()
        for (x, y) in [(near, near), (far, near), (far, far), (near, far)] {
            let dx: CGFloat = x == near ? 1 : -1, dy: CGFloat = y == near ? 1 : -1
            path.move(to: CGPoint(x: x, y: y + dy * arm))
            path.addArc(
                tangent1End: CGPoint(x: x, y: y),
                tangent2End: CGPoint(x: x + dx * arm, y: y),
                radius: radius
            )
            path.addLine(to: CGPoint(x: x + dx * arm, y: y))
        }
        return stroked(path, width: 1.9)
    }

    /// Upper half of the sun, resting on the horizon.
    public static var sun: CGPath {
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: 12, y: 12.4), radius: 4.7, startAngle: .pi, endAngle: 0, clockwise: false)
        path.closeSubpath()
        return path
    }

    /// Two waves that get shorter towards the viewer, like a reflection.
    public static var water: CGPath {
        let path = CGMutablePath()
        let step: CGFloat = 2.8
        for (y, segments) in [(CGFloat(15), 4), (18.2, 2)] {
            var x = 12 - CGFloat(segments) * step / 2
            path.move(to: CGPoint(x: x, y: y))
            for index in 0..<segments {
                path.addQuadCurve(
                    to: CGPoint(x: x + step, y: y),
                    control: CGPoint(x: x + step / 2, y: y + (index.isMultiple(of: 2) ? -1.2 : 1.2))
                )
                x += step
            }
        }
        return stroked(path, width: 1.7)
    }

    private static func stroked(_ path: CGPath, width: CGFloat) -> CGPath {
        path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
    }

    /// Template image for the menu bar; macOS tints it for light and dark menu bars.
    public static func menuBarImage(side: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(LakeshotMark().path(in: rect).cgPath)
            context.setFillColor(.black)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Lakeshot"
        return image
    }
}
