import CoreGraphics

/// All frames are in ScreenCaptureKit global points, with Y increasing downwards.
struct CaptureDisplay: Sendable {
    let id: CGDirectDisplayID
    let frame: CGRect
    let scale: CGFloat

    static func owner(of window: CGRect, in displays: [Self]) -> Self? {
        func area(_ display: Self) -> CGFloat {
            let overlap = display.frame.intersection(window)
            return overlap.width * overlap.height
        }
        guard let best = displays.max(by: { area($0) < area($1) }), area(best) > 0 else { return nil }
        return best
    }
}

struct WindowComposition {
    struct Tile {
        let display: CaptureDisplay
        let source: CGRect
        let destination: CGRect
    }

    let scale: CGFloat
    let size: CGSize
    let tiles: [Tile]

    init?(windows: [CGRect], displays: [CaptureDisplay], padding: CGFloat) {
        // Clip each window separately so empty monitors between windows don't expand the canvas.
        let regions = displays.compactMap { display -> (CaptureDisplay, CGRect)? in
            let visible = windows.reduce(CGRect.null) { bounds, frame in
                bounds.union(frame.insetBy(dx: -padding, dy: -padding).intersection(display.frame))
            }
            return visible.isEmpty ? nil : (display, visible)
        }
        guard let outputScale = regions.map({ $0.0.scale }).max() else { return nil }
        let canvas = regions.reduce(CGRect.null) { $0.union($1.1) }
        scale = outputScale
        size = CGSize(width: ceil(canvas.width * outputScale), height: ceil(canvas.height * outputScale))
        tiles = regions.map { display, region in
            Tile(display: display,
                 source: region.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY),
                 // CGContext draws from the bottom left.
                 destination: CGRect(x: (region.minX - canvas.minX) * outputScale,
                                     y: (canvas.maxY - region.maxY) * outputScale,
                                     width: region.width * outputScale, height: region.height * outputScale))
        }
    }
}
