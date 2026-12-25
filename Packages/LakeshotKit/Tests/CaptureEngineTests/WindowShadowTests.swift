@testable import CaptureEngine
import CoreGraphics
import Testing

struct WindowShadowTests {
    private func image(opaque: CGRect?) -> CGImage {
        let context = CGContext(
            data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        if let opaque {
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.05))
            context.fill(opaque)
        }
        return context.makeImage()!
    }

    @Test("Unused canvas around a window is removed, faint shadow pixels are kept")
    func trims() {
        let trimmed = image(opaque: CGRect(x: 10, y: 20, width: 120, height: 90)).trimmingTransparentMargins()
        #expect(trimmed.width == 120 && trimmed.height == 90)
        let full = image(opaque: CGRect(x: 0, y: 0, width: 300, height: 200)).trimmingTransparentMargins()
        #expect(full.width == 300 && full.height == 200)
    }

    @Test("A fully transparent picture is left alone")
    func empty() {
        let result = image(opaque: nil).trimmingTransparentMargins()
        #expect(result.width == 300 && result.height == 200)
    }
}
