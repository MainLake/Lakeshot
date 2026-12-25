import CoreDomain
import CoreGraphics
@preconcurrency import ScreenCaptureKit

/// ScreenCaptureKit requests that always end: with a result or with an error the user can act on.
enum ScreenCaptureCalls {
    static func content(onScreenOnly: Bool) async throws -> SCShareableContent {
        do {
            return try await requestContent(onScreenOnly: onScreenOnly)
        } catch let error as LakeshotError {
            // Only the deadline throws this type here; a busy capture service usually answers the second time.
            guard case .captureFailed = error else { throw error }
            return try await requestContent(onScreenOnly: onScreenOnly)
        }
    }

    static func image(
        _ filter: SCContentFilter,
        _ configuration: SCStreamConfiguration,
        limit: Duration = .seconds(8)
    ) async throws -> CGImage {
        try await withDeadline(limit) {
            try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        }
    }

    private static func requestContent(onScreenOnly: Bool) async throws -> SCShareableContent {
        try await withDeadline(.seconds(4)) {
            try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: onScreenOnly)
        }
    }
}

extension CGImage {
    /// Removes fully transparent rows and columns around the picture. Pixels are neither scaled nor changed.
    func trimmingTransparentMargins() -> CGImage {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) else { return self }
        context.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return self }
        let stride = context.bytesPerRow
        let alpha = UnsafeRawBufferPointer(start: data, count: stride * height)

        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            let row = alpha[(y * stride)..<(y * stride + width)]
            guard let first = row.firstIndex(where: { $0 != 0 }),
                  let last = row.lastIndex(where: { $0 != 0 }) else { continue }
            left = min(left, first - y * stride)
            right = max(right, last - y * stride)
            top = min(top, y)
            bottom = y
        }
        guard right >= left, bottom >= top else { return self }
        return cropping(to: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)) ?? self
    }
}
