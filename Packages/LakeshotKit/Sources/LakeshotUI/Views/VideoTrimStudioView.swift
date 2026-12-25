import AppKit
import AVFoundation
import AVKit
import CoreDomain
import LakeshotDesignSystem
import Observation
import SwiftUI

/// Presentation state for the post-recording Trim & GIF window: preview playback, range selection,
/// and background trim / GIF export work with progress and cancellation.
@MainActor
@Observable
final class VideoTrimStudioModel {
    enum Activity: Equatable {
        case idle
        case trimming
        case exportingGIF(progress: Double)
    }

    struct Outcome: Equatable {
        let message: String
        let fileURL: URL
    }

    let summary: RecordedVideoSummary
    var startSeconds: Double
    var endSeconds: Double
    var playheadSeconds: Double = 0
    var isPlaying = false
    var gifOptions = GIFExportOptions()
    private(set) var activity: Activity = .idle
    private(set) var outcome: Outcome?
    private(set) var errorMessage: String?

    @ObservationIgnored let player: AVPlayer
    @ObservationIgnored private let service: any VideoPostProcessingServiceProtocol
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var workTask: Task<Void, Never>?

    init(summary: RecordedVideoSummary, service: any VideoPostProcessingServiceProtocol) {
        self.summary = summary
        self.service = service
        self.startSeconds = 0
        self.endSeconds = summary.durationSeconds
        self.player = AVPlayer(url: summary.fileURL)
        self.player.actionAtItemEnd = .pause

        let interval = CMTime(value: 1, timescale: 30)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let seconds = time.seconds
            MainActor.assumeIsolated {
                self?.handlePlayerTick(seconds)
            }
        }
    }

    // MARK: Derived State

    var durationSeconds: Double { summary.durationSeconds }

    /// Handles can never get closer than this, so a selection is always exportable.
    var minimumSelectionSeconds: Double { min(0.2, durationSeconds / 2) }

    var selection: VideoTimeRange {
        VideoTimeRange(startSeconds: startSeconds, endSeconds: endSeconds)
    }

    var isWholeVideoSelected: Bool {
        startSeconds <= 0.01 && endSeconds >= durationSeconds - 0.01
    }

    var isBusy: Bool { activity != .idle }

    var gifExceedsDurationLimit: Bool {
        selection.durationSeconds > GIFExportOptions.maximumDurationSeconds + 0.05
    }

    /// The part of the selection a GIF will actually cover (limited to the maximum GIF duration).
    var gifRange: VideoTimeRange {
        selection.limited(toMaximumDuration: GIFExportOptions.maximumDurationSeconds)
    }

    var gifFrameCount: Int {
        gifOptions.frameCount(forDuration: gifRange.durationSeconds)
    }

    var gifPixelSize: (width: Int, height: Int) {
        gifOptions.outputPixelSize(sourceWidth: summary.pixelWidth, sourceHeight: summary.pixelHeight)
    }

    // MARK: Playback & Selection

    func togglePlayback() {
        if isPlaying {
            player.pause()
            isPlaying = false
            return
        }
        if playheadSeconds < startSeconds || playheadSeconds >= endSeconds - 0.05 {
            seek(to: startSeconds)
        }
        player.play()
        isPlaying = true
    }

    func setStart(_ seconds: Double) {
        pauseForEditing()
        startSeconds = min(max(0, seconds), endSeconds - minimumSelectionSeconds)
        seek(to: startSeconds)
    }

    func setEnd(_ seconds: Double) {
        pauseForEditing()
        endSeconds = max(min(durationSeconds, seconds), startSeconds + minimumSelectionSeconds)
        seek(to: endSeconds)
    }

    func scrub(to seconds: Double) {
        pauseForEditing()
        seek(to: min(max(0, seconds), durationSeconds))
    }

    func markStartAtPlayhead() {
        setStart(playheadSeconds)
    }

    func markEndAtPlayhead() {
        setEnd(playheadSeconds)
    }

    func resetSelection() {
        pauseForEditing()
        startSeconds = 0
        endSeconds = durationSeconds
        seek(to: 0)
    }

    private func pauseForEditing() {
        if isPlaying {
            player.pause()
            isPlaying = false
        }
    }

    private func seek(to seconds: Double) {
        playheadSeconds = seconds
        player.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    private func handlePlayerTick(_ seconds: Double) {
        guard isPlaying, seconds.isFinite else { return }
        playheadSeconds = min(max(seconds, 0), endSeconds)
        let reachedSelectionEnd = seconds >= endSeconds - 0.01
        let stoppedAtFileEnd = player.timeControlStatus == .paused
        if reachedSelectionEnd || stoppedAtFileEnd {
            player.pause()
            isPlaying = false
            seek(to: startSeconds)
        }
    }

    // MARK: Background Work

    func saveTrimmedCopy() {
        guard !isBusy else { return }
        pauseForEditing()
        let range = selection
        let sourceURL = summary.fileURL
        let service = self.service
        beginWork(.trimming)
        workTask = Task { [weak self] in
            do {
                let url = try await service.trimVideo(at: sourceURL, to: range)
                self?.finishWork(outcome: Outcome(message: "Saved trimmed copy", fileURL: url))
            } catch {
                self?.finishWork(error: error)
            }
        }
    }

    func exportGIF() {
        guard !isBusy else { return }
        pauseForEditing()
        let range = gifRange
        let options = gifOptions
        let sourceURL = summary.fileURL
        let service = self.service
        let reportProgress: @Sendable (Double) -> Void = { [weak self] progress in
            Task { @MainActor [weak self] in
                self?.updateGIFProgress(progress)
            }
        }
        beginWork(.exportingGIF(progress: 0))
        workTask = Task { [weak self] in
            do {
                let url = try await service.exportGIF(
                    from: sourceURL,
                    range: range,
                    options: options,
                    onProgress: reportProgress
                )
                self?.finishWork(outcome: Outcome(message: "Exported GIF", fileURL: url))
            } catch {
                self?.finishWork(error: error)
            }
        }
    }

    func cancelWork() {
        workTask?.cancel()
    }

    /// Stops playback and any running export. Called when the window goes away.
    func shutdown() {
        workTask?.cancel()
        workTask = nil
        player.pause()
        isPlaying = false
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        player.replaceCurrentItem(with: nil)
    }

    private func beginWork(_ newActivity: Activity) {
        outcome = nil
        errorMessage = nil
        activity = newActivity
    }

    private func updateGIFProgress(_ progress: Double) {
        guard case .exportingGIF(let current) = activity else { return }
        activity = .exportingGIF(progress: max(current, min(1, progress)))
    }

    private func finishWork(outcome: Outcome) {
        activity = .idle
        workTask = nil
        self.outcome = outcome
    }

    private func finishWork(error: Error) {
        activity = .idle
        workTask = nil
        errorMessage = error is CancellationError ? "Cancelled. No file was saved." : error.localizedDescription
    }
}

/// Post-recording window: AVPlayer preview, start/end selection, lossless "Save Trimmed Copy" and "Export GIF".
struct VideoTrimStudioView: View {
    enum Focus: Sendable {
        case trim
        case gif
    }

    @Bindable var model: VideoTrimStudioModel
    let focus: Focus
    let onReveal: (URL) -> Void
    let onCopyFile: (URL) -> Void

    @State private var copiedFileURL: URL?

    var body: some View {
        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(LakeshotTheme.panelBackground)

            Divider()

            VStack(spacing: 12) {
                PlayerSurfaceView(player: model.player)
                    .frame(minHeight: 110)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusMedium, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusMedium, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
                    )

                transportRow

                TrimRangeSlider(
                    durationSeconds: model.durationSeconds,
                    startSeconds: model.startSeconds,
                    endSeconds: model.endSeconds,
                    playheadSeconds: model.playheadSeconds,
                    onStartChanged: model.setStart,
                    onEndChanged: model.setEnd,
                    onScrub: model.scrub
                )
                .frame(height: 40)
                .disabled(model.isBusy)

                HStack(alignment: .top, spacing: 12) {
                    trimCard
                    gifCard
                }
            }
            .padding(18)

            Divider()

            statusBar
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(LakeshotTheme.panelBackground)
        }
        .frame(minWidth: 720, minHeight: 500)
    }

    // MARK: Sections

    private var headerBar: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(LakeshotTheme.accentPrimary.opacity(0.14))
                    .frame(width: 30, height: 30)
                Image(systemName: "scissors")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(LakeshotTheme.accentPrimary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(model.summary.fileURL.lastPathComponent)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(summaryLine)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
            Button("Reveal in Finder") {
                onReveal(model.summary.fileURL)
            }
            .controlSize(.small)
        }
    }

    private var summaryLine: String {
        let summary = model.summary
        var parts = [
            RecordingSummaryFormatter.clock(summary.durationSeconds),
            "\(summary.pixelWidth)×\(summary.pixelHeight)",
            RecordingSummaryFormatter.fileSize(summary.fileSizeBytes)
        ]
        if summary.audioTrackCount == 1 {
            parts.append("1 audio track")
        } else if summary.audioTrackCount > 1 {
            parts.append("\(summary.audioTrackCount) audio tracks")
        }
        return parts.joined(separator: " · ")
    }

    private var transportRow: some View {
        HStack(spacing: 10) {
            Button {
                model.togglePlayback()
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusSmall, style: .continuous)
                            .fill(LakeshotTheme.brandGradient)
                    )
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            .help(model.isPlaying ? "Pause" : "Play the selected range")
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")

            Text("\(RecordingSummaryFormatter.preciseClock(model.playheadSeconds)) / \(RecordingSummaryFormatter.preciseClock(model.durationSeconds))")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)

            Spacer()

            Text("Selection \(RecordingSummaryFormatter.preciseClock(model.startSeconds)) – \(RecordingSummaryFormatter.preciseClock(model.endSeconds)) (\(String(format: "%.1f", model.selection.durationSeconds))s)")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))

            Button("Set Start") { model.markStartAtPlayhead() }
                .help("Move the start of the selection to the playhead")
            Button("Set End") { model.markEndAtPlayhead() }
                .help("Move the end of the selection to the playhead")
            Button("Reset") { model.resetSelection() }
                .disabled(model.isWholeVideoSelected)
                .help("Select the whole video again")
        }
        .controlSize(.small)
        .disabled(model.isBusy)
    }

    private var trimCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Trim", systemImage: "scissors")
                .font(.system(size: 13, weight: .semibold))
            Text("Saves the selection as a new file next to the original. No re-encoding, so quality and all audio tracks are kept.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            if model.isWholeVideoSelected {
                Text("Drag the handles to choose what to keep.")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            primaryButton(
                "Save Trimmed Copy",
                systemImage: "square.and.arrow.down",
                isProminent: focus == .trim,
                isDisabled: model.isBusy || model.isWholeVideoSelected
            ) {
                model.saveTrimmedCopy()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 172, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusMedium, style: .continuous)
                .fill(LakeshotTheme.elevatedControlFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusMedium, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }

    private var gifCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Export GIF", systemImage: "photo.stack")
                .font(.system(size: 13, weight: .semibold))

            HStack(spacing: 8) {
                Text("Frame rate")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .leading)
                Picker("Frame rate", selection: $model.gifOptions.framesPerSecond) {
                    ForEach(GIFExportOptions.supportedFrameRates, id: \.self) { fps in
                        Text("\(fps) fps").tag(fps)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            HStack(spacing: 8) {
                Text("Max width")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .leading)
                Picker("Max width", selection: $model.gifOptions.maxPixelWidth) {
                    ForEach(GIFExportOptions.supportedMaxWidths, id: \.self) { width in
                        Text("\(width) px").tag(width)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            if model.gifExceedsDurationLimit {
                Label(
                    "Selection is \(Int(model.selection.durationSeconds.rounded()))s. GIFs are limited to \(Int(GIFExportOptions.maximumDurationSeconds))s, so only the first \(Int(GIFExportOptions.maximumDurationSeconds))s of it will be exported.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("\(model.isWholeVideoSelected ? "Whole video" : "Selected range") · \(model.gifFrameCount) frames · \(model.gifPixelSize.width)×\(model.gifPixelSize.height)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Spacer(minLength: 0)

            primaryButton(
                model.gifExceedsDurationLimit
                    ? "Export First \(Int(GIFExportOptions.maximumDurationSeconds))s as GIF"
                    : "Export GIF",
                systemImage: "photo.stack",
                isProminent: focus == .gif,
                isDisabled: model.isBusy
            ) {
                model.exportGIF()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 172, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusMedium, style: .continuous)
                .fill(LakeshotTheme.elevatedControlFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusMedium, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .disabled(model.isBusy)
    }

    @ViewBuilder
    private var statusBar: some View {
        HStack(spacing: 10) {
            switch model.activity {
            case .trimming:
                ProgressView()
                    .controlSize(.small)
                Text("Saving trimmed copy…")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Button("Cancel") { model.cancelWork() }
                    .controlSize(.small)

            case .exportingGIF(let progress):
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.12))
                        Capsule()
                            .fill(LakeshotTheme.brandGradient)
                            .frame(width: max(8, geometry.size.width * min(max(progress, 0), 1)))
                    }
                }
                .frame(width: 260, height: 8)
                .accessibilityElement()
                .accessibilityLabel("GIF export progress")
                .accessibilityValue("\(Int((progress * 100).rounded())) percent")
                Text("Exporting GIF… \(Int((progress * 100).rounded()))%")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                Spacer()
                Button("Cancel") { model.cancelWork() }
                    .controlSize(.small)

            case .idle:
                if let outcome = model.outcome {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(LakeshotTheme.successEmerald)
                    Text("\(outcome.message): \(outcome.fileURL.lastPathComponent)")
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(copiedFileURL == outcome.fileURL ? "Copied" : "Copy file") {
                        onCopyFile(outcome.fileURL)
                        copiedFileURL = outcome.fileURL
                    }
                    .controlSize(.small)
                    Button("Reveal in Finder") { onReveal(outcome.fileURL) }
                        .controlSize(.small)
                } else if let errorMessage = model.errorMessage {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(2)
                    Spacer()
                } else {
                    Text("Drag the blue handles to pick a range. Space plays the selection. The original recording is never modified.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
        .frame(minHeight: 24)
    }

    private func primaryButton(
        _ title: String,
        systemImage: String,
        isProminent: Bool,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(isDisabled ? Color.secondary : isProminent ? Color.white : LakeshotTheme.accentPrimary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusSmall, style: .continuous)
                    .fill(isDisabled ? AnyShapeStyle(Color.primary.opacity(0.08)) : isProminent ? AnyShapeStyle(LakeshotTheme.brandGradient) : AnyShapeStyle(LakeshotTheme.accentPrimary.opacity(0.14)))
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}

/// Chrome-less AVPlayerView; transport is driven by the studio's own controls so playback stays inside the selection.
private struct PlayerSurfaceView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) {
        nsView.player = nil
    }
}

/// Timeline with a start handle, an end handle and a playhead. Clicking or dragging the track scrubs the preview.
private struct TrimRangeSlider: View {
    let durationSeconds: Double
    let startSeconds: Double
    let endSeconds: Double
    let playheadSeconds: Double
    let onStartChanged: (Double) -> Void
    let onEndChanged: (Double) -> Void
    let onScrub: (Double) -> Void

    private let handleWidth: CGFloat = 12
    private let coordinateSpaceName = "LakeshotTrimTrack"

    var body: some View {
        GeometryReader { geometry in
            let trackWidth = max(1, geometry.size.width - handleWidth * 2)
            let height = geometry.size.height
            let startX = position(of: startSeconds, trackWidth: trackWidth)
            let endX = position(of: endSeconds, trackWidth: trackWidth)
            let playheadX = position(of: playheadSeconds, trackWidth: trackWidth)

            ZStack(alignment: .topLeading) {
                // Full timeline
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.10))
                    .frame(width: trackWidth, height: height - 8)
                    .offset(x: handleWidth, y: 4)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpaceName))
                            .onChanged { value in
                                onScrub(seconds(at: value.location.x, trackWidth: trackWidth))
                            }
                    )

                // Selected range
                Rectangle()
                    .fill(LakeshotTheme.accentPrimary.opacity(0.28))
                    .overlay(
                        Rectangle().strokeBorder(LakeshotTheme.accentPrimary, lineWidth: 2)
                    )
                    .frame(width: max(0, endX - startX), height: height - 8)
                    .offset(x: handleWidth + startX, y: 4)
                    .allowsHitTesting(false)

                // Playhead
                Capsule()
                    .fill(Color.primary)
                    .frame(width: 2, height: height)
                    .offset(x: handleWidth + playheadX - 1)
                    .allowsHitTesting(false)

                handle(systemImage: "chevron.compact.left", height: height)
                    .offset(x: startX)
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpaceName))
                            .onChanged { value in
                                onStartChanged(seconds(at: value.location.x + handleWidth / 2, trackWidth: trackWidth))
                            }
                    )
                    .help("Drag to set where the selection starts")

                handle(systemImage: "chevron.compact.right", height: height)
                    .offset(x: handleWidth + endX)
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpaceName))
                            .onChanged { value in
                                onEndChanged(seconds(at: value.location.x - handleWidth / 2, trackWidth: trackWidth))
                            }
                    )
                    .help("Drag to set where the selection ends")
            }
            .coordinateSpace(name: coordinateSpaceName)
        }
    }

    private func handle(systemImage: String, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(LakeshotTheme.accentPrimary)
            .frame(width: handleWidth, height: height)
            .overlay(
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            )
            .contentShape(Rectangle().inset(by: -4))
    }

    private func position(of seconds: Double, trackWidth: CGFloat) -> CGFloat {
        guard durationSeconds > 0 else { return 0 }
        return CGFloat(min(max(0, seconds / durationSeconds), 1)) * trackWidth
    }

    /// `x` is measured in the slider's coordinate space, where the track begins after the leading handle.
    private func seconds(at x: CGFloat, trackWidth: CGFloat) -> Double {
        let fraction = min(max(0, (x - handleWidth) / trackWidth), 1)
        return Double(fraction) * durationSeconds
    }
}
