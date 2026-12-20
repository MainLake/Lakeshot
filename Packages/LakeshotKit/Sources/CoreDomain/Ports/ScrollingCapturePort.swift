import CoreGraphics
import Foundation

/// Region of one display the user scrolls while Lakeshot stitches the frames into a single tall image.
public struct ScrollingCaptureRequest: Sendable, Equatable {
    /// Display that contains the region (`FrozenDisplaySnapshot.displayID`).
    public let displayID: UInt32
    /// Region in points relative to that display's top-left corner.
    public let regionInDisplayPoints: CGRect
    /// Backing scale factor of that display.
    public let scaleFactor: CGFloat

    public init(displayID: UInt32, regionInDisplayPoints: CGRect, scaleFactor: CGFloat) {
        self.displayID = displayID
        self.regionInDisplayPoints = regionInDisplayPoints
        self.scaleFactor = scaleFactor
    }
}

/// Live state of a running scrolling capture, reported after every processed frame.
public struct ScrollingCaptureProgress: Sendable, Equatable {
    /// Height of the stitched image so far, in pixels.
    public let stitchedPixelHeight: Int
    /// Width of the stitched image, in pixels.
    public let pixelWidth: Int
    /// Frames that contributed new rows (the first frame included).
    public let stitchedFrameCount: Int
    /// The latest frame could not be aligned with the stitched content (scrolled up or too fast).
    public let isTrackingLost: Bool
    /// The maximum output height was reached; further scrolling is ignored.
    public let hasReachedHeightLimit: Bool

    public init(
        stitchedPixelHeight: Int,
        pixelWidth: Int,
        stitchedFrameCount: Int,
        isTrackingLost: Bool,
        hasReachedHeightLimit: Bool
    ) {
        self.stitchedPixelHeight = stitchedPixelHeight
        self.pixelWidth = pixelWidth
        self.stitchedFrameCount = stitchedFrameCount
        self.isTrackingLost = isTrackingLost
        self.hasReachedHeightLimit = hasReachedHeightLimit
    }
}

/// Driven port for scrolling capture: the user scrolls the content, the adapter samples and stitches it.
public protocol ScrollingCaptureEngineProtocol: Sendable {
    /// Starts sampling the region. Throws if permission is missing or the display is gone.
    /// Any capture that is still running is cancelled first.
    func startScrollingCapture(
        _ request: ScrollingCaptureRequest,
        onProgress: @escaping @Sendable (ScrollingCaptureProgress) -> Void
    ) async throws
    /// Stops sampling and returns the stitched image.
    func finishScrollingCapture() async throws -> CapturedArtifact
    /// Stops sampling and discards everything captured so far.
    func cancelScrollingCapture() async
}
