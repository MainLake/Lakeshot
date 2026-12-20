import AppKit
import CoreDomain
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit

/// ScreenCaptureKit adapter for scrolling capture: samples one display region a few times per second
/// (excluding Lakeshot's own windows) and feeds the frames to `ScrollingImageStitcher`.
public actor ScreenCaptureKitScrollingEngine: ScrollingCaptureEngineProtocol {
    private struct Session {
        let id: UUID
        let filter: SCContentFilter
        let configuration: SCStreamConfiguration
        let scaleFactor: CGFloat
        let onProgress: @Sendable (ScrollingCaptureProgress) -> Void
        var stitcher: ScrollingImageStitcher
    }

    private let sampleInterval: Duration
    private let stitcherConfiguration: ScrollingImageStitcher.Configuration
    private var session: Session?
    private var samplingTask: Task<Void, Never>?

    public init(
        framesPerSecond: Double = 8,
        stitcherConfiguration: ScrollingImageStitcher.Configuration = .init()
    ) {
        self.sampleInterval = .milliseconds(Int(1_000 / max(1, framesPerSecond)))
        self.stitcherConfiguration = stitcherConfiguration
    }

    public func startScrollingCapture(
        _ request: ScrollingCaptureRequest,
        onProgress: @escaping @Sendable (ScrollingCaptureProgress) -> Void
    ) async throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw LakeshotError.screenPermissionDenied
        }
        await cancelScrollingCapture()

        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == request.displayID }) else {
            throw LakeshotError.noDisplayAvailable
        }

        // Whole points keep the captured pixels aligned with the display's pixel grid.
        let displayBounds = CGRect(x: 0, y: 0, width: display.width, height: display.height)
        let region = request.regionInDisplayPoints.integral.intersection(displayBounds)
        guard !region.isNull, region.width >= 8, region.height >= 24 else {
            throw LakeshotError.captureFailed(reason: "The selected area is too small for a scrolling capture.")
        }

        // Excluding the whole application also hides panels that Lakeshot opens after this point
        // (region frame, Done/Cancel controls).
        let ownBundleID = Bundle.main.bundleIdentifier
        let filter: SCContentFilter
        if let ownApplication = content.applications.first(where: { $0.bundleIdentifier == ownBundleID }) {
            filter = SCContentFilter(display: display, excludingApplications: [ownApplication], exceptingWindows: [])
        } else {
            let ownWindows = content.windows.filter { $0.owningApplication?.bundleIdentifier == ownBundleID }
            filter = SCContentFilter(display: display, excludingWindows: ownWindows)
        }

        let configuration = SCStreamConfiguration()
        configuration.sourceRect = region
        configuration.width = max(1, Int((region.width * request.scaleFactor).rounded()))
        configuration.height = max(1, Int((region.height * request.scaleFactor).rounded()))
        configuration.showsCursor = false
        configuration.capturesAudio = false

        let firstFrame = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: configuration
        )

        var newSession = Session(
            id: UUID(),
            filter: filter,
            configuration: configuration,
            scaleFactor: request.scaleFactor,
            onProgress: onProgress,
            stitcher: ScrollingImageStitcher(configuration: stitcherConfiguration)
        )
        let outcome = newSession.stitcher.append(firstFrame)
        session = newSession
        report(outcome)

        let sessionID = newSession.id
        let interval = sampleInterval
        samplingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                await self.sampleFrame(for: sessionID)
            }
        }
    }

    public func finishScrollingCapture() async throws -> CapturedArtifact {
        guard let sessionID = session?.id else {
            throw LakeshotError.captureFailed(reason: "No scrolling capture is in progress.")
        }
        await stopSampling()
        // One last sample so the final scroll position is included even between two ticks.
        await sampleFrame(for: sessionID)

        guard let finished = session, finished.id == sessionID else {
            throw LakeshotError.captureFailed(reason: "The scrolling capture was cancelled.")
        }
        session = nil
        guard let image = finished.stitcher.makeImage() else {
            throw LakeshotError.captureFailed(reason: "No frames were captured.")
        }
        return CapturedArtifact(image: image, mode: .scrolling, scaleFactor: finished.scaleFactor)
    }

    public func cancelScrollingCapture() async {
        session = nil
        await stopSampling()
    }

    // MARK: - Sampling

    private func stopSampling() async {
        let task = samplingTask
        samplingTask = nil
        task?.cancel()
        await task?.value
    }

    private func sampleFrame(for sessionID: UUID) async {
        guard let current = session, current.id == sessionID,
              !current.stitcher.hasReachedHeightLimit else {
            return
        }
        guard let frame = try? await SCScreenshotManager.captureImage(
            contentFilter: current.filter,
            configuration: current.configuration
        ) else {
            return
        }
        // The actor was free while the screenshot was taken: the session may be gone or replaced.
        guard session?.id == sessionID else { return }
        if let outcome = session?.stitcher.append(frame) {
            report(outcome)
        }
    }

    private func report(_ outcome: ScrollingImageStitcher.FrameOutcome) {
        guard let session else { return }
        session.onProgress(
            ScrollingCaptureProgress(
                stitchedPixelHeight: session.stitcher.stitchedPixelHeight,
                pixelWidth: session.stitcher.pixelWidth,
                stitchedFrameCount: session.stitcher.acceptedFrameCount,
                isTrackingLost: outcome == .unmatched,
                hasReachedHeightLimit: session.stitcher.hasReachedHeightLimit
            )
        )
    }
}
