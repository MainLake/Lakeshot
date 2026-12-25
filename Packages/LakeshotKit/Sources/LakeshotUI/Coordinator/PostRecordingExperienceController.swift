import AppKit
import CoreDomain
import Foundation
import MacSystemBridge
import SwiftUI

/// Owns everything that happens after a single-file recording is saved: the floating recording card
/// and the Trim & GIF window. Keeps `LakeshotCoordinator` free of video post-processing details.
@MainActor
final class PostRecordingExperienceController: NSObject, NSWindowDelegate {
    private let service: any VideoPostProcessingServiceProtocol
    private let overlayController = RecordingQuickAccessOverlayController()
    private var studioWindow: NSWindow?
    private var studioModel: VideoTrimStudioModel?
    private var presentationTask: Task<Void, Never>?

    init(service: any VideoPostProcessingServiceProtocol) {
        self.service = service
    }

    /// Shows the floating card for a freshly saved recording.
    /// If the file cannot be inspected, falls back to revealing it in Finder so the recording is never "lost".
    func presentCard(
        for recordingURL: URL,
        corner: PreviewCornerPosition,
        durationSeconds: Double
    ) {
        presentationTask?.cancel()
        let service = self.service
        presentationTask = Task { [weak self] in
            do {
                let summary = try await service.loadSummary(of: recordingURL)
                let thumbnail = try? await service.generateThumbnail(
                    of: recordingURL,
                    atSeconds: min(1.0, summary.durationSeconds / 2),
                    maxPixelSize: 720
                )
                guard !Task.isCancelled, let self else { return }
                self.overlayController.present(
                    summary: summary,
                    thumbnail: thumbnail,
                    corner: corner,
                    durationSeconds: durationSeconds
                ) { [weak self] action in
                    self?.handle(action, summary: summary)
                }
            } catch {
                guard !Task.isCancelled else { return }
                MacSharingBridge.revealInFinder(recordingURL)
            }
        }
    }

    func screenConfigurationDidChange() {
        overlayController.screenConfigurationDidChange()
    }

    private func handle(_ action: RecordingOverlayAction, summary: RecordedVideoSummary) {
        switch action {
        case .open:
            NSWorkspace.shared.open(summary.fileURL)
        case .revealInFinder:
            MacSharingBridge.revealInFinder(summary.fileURL)
        case .copyFile:
            MacSharingBridge.copyFileToClipboard(summary.fileURL)
        case .trim:
            openStudio(for: summary, focus: .trim)
        case .exportGIF:
            openStudio(for: summary, focus: .gif)
        case .dismiss:
            break
        }
    }

    // MARK: - Trim & GIF Window

    private func openStudio(for summary: RecordedVideoSummary, focus: VideoTrimStudioView.Focus) {
        closeStudio()

        let model = VideoTrimStudioModel(summary: summary, service: service)
        let studioView = VideoTrimStudioView(
            model: model,
            focus: focus,
            onReveal: { url in MacSharingBridge.revealInFinder(url) },
            onCopyFile: { url in MacSharingBridge.copyFileToClipboard(url) }
        )

        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 820, height: 700),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Lakeshot Trim & GIF Export"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: studioView)
        ScreenPlacement.place(window, preferredContentSize: CGSize(width: 820, height: 700))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        studioWindow = window
        studioModel = model
    }

    private func closeStudio() {
        guard let window = studioWindow else { return }
        window.delegate = nil
        releaseStudio()
        window.orderOut(nil)
        window.close()
    }

    /// Stops playback / running exports and drops the SwiftUI tree so the player and decoder memory are freed.
    private func releaseStudio() {
        studioModel?.shutdown()
        studioModel = nil
        studioWindow?.contentView = nil
        studioWindow = nil
    }

    func windowWillClose(_ notification: Notification) {
        releaseStudio()
    }
}
