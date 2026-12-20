import AppKit
import CoreDomain
import LakeshotDesignSystem
import MacSystemBridge
import SwiftUI

/// High-contrast, self-explanatory Menu Bar hub with zero muddy transparency.
public struct MenuBarPopoverView: View {
    private let coordinator: LakeshotCoordinator

    /// Info.plist is the single source of truth for the version.
    private static let appVersion = Bundle.main
        .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    public init(coordinator: LakeshotCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            if !coordinator.permissionStatus.screenCaptureGranted {
                permissionWarningCard
            }

            if let banner = coordinator.statusBannerMessage {
                Text(banner)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(LakeshotTheme.accentPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(LakeshotTheme.accentPrimary.opacity(0.14))
                    )
            }

            if coordinator.isRecordingVideo {
                activeRecordingHeroCard
                Divider()
                captureSection
            } else {
                captureSection
                Divider()
                recordingSection
            }

            if coordinator.settings.captureHistoryEnabled && !coordinator.recentCaptures.isEmpty {
                Divider()
                RecentCapturesStrip(coordinator: coordinator)
            }

            Divider()

            footerSection
        }
        .padding(.horizontal, 15)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .frame(width: 356)
        .fixedSize(horizontal: false, vertical: true)
        .background(LakeshotTheme.panelBackground)
        .task {
            await coordinator.refreshSystemContext()
        }
    }

    private var headerSection: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(LakeshotTheme.brandGradient)
                    .frame(width: 30, height: 30)

                Image(systemName: "camera.aperture")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text("Lakeshot")
                        .font(.system(size: 14.5, weight: .bold))
                    Text("v\(Self.appVersion)")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(LakeshotTheme.accentPrimary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(LakeshotTheme.accentPrimary.opacity(0.15))
                        )
                }
                Text("Screenshots & Studio Screen Recorder")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                coordinator.openSettingsWindow()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 11.5))
                    Text("Settings")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(LakeshotTheme.elevatedControlFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var permissionWarningCard: some View {
        Button {
            coordinator.openOnboardingWindow()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Grant Screen Recording Access")
                        .font(.system(size: 12, weight: .bold))
                    Text("Click here to complete 1-time macOS setup")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.orange.opacity(0.15))
            )
        }
        .buttonStyle(.plain)
    }

    private var captureSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("SCREENSHOTS")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(.secondary)
                .padding(.leading, 2)

            LakeshotActionPill(
                title: "Capture Area",
                subtitle: "Crosshair + pixel magnifier loupe",
                systemImage: "viewfinder",
                shortcutHint: coordinator.shortcutLabel(for: .captureArea),
                isProminent: true
            ) {
                coordinator.startAreaCapture()
            }

            LakeshotActionPill(
                title: "Capture Window",
                subtitle: "Visual picker — works even behind full-screen apps",
                systemImage: "macwindow",
                shortcutHint: coordinator.shortcutLabel(for: .captureWindow)
            ) {
                coordinator.openWindowCapturePicker(allowMultipleByDefault: false)
            }

            HStack(spacing: 6) {
                compactCaptureButton(title: "Multiple Windows", icon: "rectangle.split.2x1.fill", hint: nil) {
                    coordinator.openWindowCapturePicker(allowMultipleByDefault: true)
                }
                .help("Arrange 2 or more windows side by side")

                compactCaptureButton(title: "Scrolling", icon: "arrow.down.to.line.compact", hint: nil) {
                    coordinator.startScrollingCapture()
                }
                .help("Select an area, scroll down, get one long image")
            }

            HStack(spacing: 6) {
                compactCaptureButton(
                    title: "Fullscreen",
                    icon: "display",
                    hint: coordinator.shortcutLabel(for: .captureFullscreen)
                ) {
                    coordinator.triggerFullscreenCapture()
                }

                compactCaptureButton(
                    title: "Copy Text (OCR)",
                    icon: "text.viewfinder",
                    hint: nil
                ) {
                    coordinator.triggerAreaOCRCapture()
                }
            }
        }
    }

    private var activeRecordingHeroCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(LakeshotTheme.recordingRed)
                        .frame(width: 8, height: 8)
                    Text("RECORDING IN PROGRESS")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(LakeshotTheme.recordingRed)
                }

                Spacer()

                Text(formattedDuration(coordinator.recordingElapsedSeconds))
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }

            Button {
                coordinator.stopActiveRecording()
            } label: {
                HStack {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                    Text("Stop & Save Recording")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                    Spacer()
                    Text(coordinator.shortcutLabel(for: .toggleRecording))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(LakeshotTheme.recordingRed)
                )
            }
            .buttonStyle(.plain)

            // Live mid-recording visual toggles
            HStack(spacing: 6) {
                effectToggleChip(
                    title: "Click Ripple",
                    icon: "target",
                    isActive: coordinator.settings.recording.animateMouseClicks,
                    helpText: "Toggle click ripple animations live"
                ) {
                    coordinator.toggleLiveRecordingClickRipples()
                }

                effectToggleChip(
                    title: "Keystrokes",
                    icon: "keyboard",
                    isActive: coordinator.settings.recording.showKeystrokeHUD,
                    helpText: "Toggle live keystroke & typing banner"
                ) {
                    coordinator.toggleLiveRecordingKeystrokeHUD()
                }
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(LakeshotTheme.recordingRed.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(LakeshotTheme.recordingRed.opacity(0.32), lineWidth: 1)
        )
    }

    private var recordingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("SCREEN & MEETING RECORDER")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(coordinator.settings.recording.resolutionPreset.shortBadge) · \(coordinator.settings.recording.codec == .hevc ? "HEVC" : "H.264") · \(coordinator.settings.recording.framesPerSecond)fps · \(coordinator.settings.recording.containerFormat.rawValue.uppercased())")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)

            VStack(spacing: 7) {
                resolutionAndFrameRateRow
                appAudioSelectorBox
                microphoneSelectorBox
                visualEffectsToggleRow

                // 3 Clear Recording Launch Modes
                HStack(spacing: 6) {
                    recordingStartButton(
                        title: "Full Screen",
                        subtitle: coordinator.shortcutLabel(for: .toggleRecording),
                        icon: "record.circle.fill",
                        prominent: true
                    ) {
                        coordinator.startFullscreenRecording()
                    }

                    recordingStartButton(
                        title: "Window(s)",
                        subtitle: "1 or 2+ Studio",
                        icon: "rectangle.split.2x1",
                        prominent: false
                    ) {
                        coordinator.openWindowRecordingPicker()
                    }

                    recordingStartButton(
                        title: "Custom Area",
                        subtitle: "Crop region",
                        icon: "viewfinder.rectangular",
                        prominent: false
                    ) {
                        coordinator.startAreaRecording()
                    }
                }
            }
        }
    }

    private var resolutionAndFrameRateRow: some View {
        HStack(spacing: 6) {
            Menu {
                Text("Recording Resolution:")
                ForEach(RecordingResolutionPreset.allCases, id: \.self) { preset in
                    Button {
                        coordinator.updateSettings { $0.recording.resolutionPreset = preset }
                        if preset == .customDimensions {
                            coordinator.openSettingsWindow()
                        }
                    } label: {
                        HStack {
                            Text(preset.displayName)
                            if coordinator.settings.recording.resolutionPreset == preset {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "aspectratio.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(LakeshotTheme.accentPrimary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Resolution")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(resolutionSummaryLabel)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(LakeshotTheme.elevatedControlFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            Menu {
                Text("Frame Rate:")
                ForEach(RecordingConfiguration.supportedFrameRates, id: \.self) { fps in
                    Button("\(fps) FPS\(fps == 120 ? " (ProMotion)" : (fps == 30 ? " (Meetings)" : ""))") {
                        coordinator.updateSettings { $0.recording.framesPerSecond = fps }
                    }
                }
                Divider()
                Text("Quality / File Size:")
                ForEach(RecordingQualityPreset.allCases, id: \.self) { quality in
                    Button(quality.displayName) {
                        coordinator.updateSettings { $0.recording.qualityPreset = quality }
                    }
                }
                Divider()
                Text("Container Format:")
                ForEach(VideoContainerFormat.allCases, id: \.self) { container in
                    Button(container.displayName) {
                        coordinator.updateSettings { $0.recording.containerFormat = container }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "speedometer")
                        .font(.system(size: 11.5))
                        .foregroundStyle(LakeshotTheme.accentPrimary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("FPS & Format")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text("\(coordinator.settings.recording.framesPerSecond) FPS · \(coordinator.settings.recording.containerFormat.rawValue.uppercased())")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(width: 138)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(LakeshotTheme.elevatedControlFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var resolutionSummaryLabel: String {
        let rec = coordinator.settings.recording
        if rec.resolutionPreset == .customDimensions {
            return "\(rec.customMaxWidth)×\(rec.customMaxHeight)"
        }
        return rec.resolutionPreset.shortBadge
    }

    private var appAudioSelectorBox: some View {
        Menu {
            Button("Record All System Audio (Default)") {
                coordinator.updateSettings { $0.recording.systemAudioFilter = .entireSystem }
            }
            Button("Mute Internal System Audio") {
                coordinator.updateSettings { $0.recording.systemAudioFilter = .muted }
            }
            if !coordinator.runningApplications.isEmpty {
                Divider()
                Text("Record Audio from Only One Application:")
                ForEach(coordinator.runningApplications) { app in
                    Button("Only \(app.name)") {
                        coordinator.updateSettings {
                            $0.recording.systemAudioFilter = .specificApplication(
                                bundleIdentifier: app.id,
                                displayName: app.name
                            )
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: coordinator.settings.recording.systemAudioFilter == .muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(LakeshotTheme.accentPrimary)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text("System / Meeting Audio")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(systemAudioSummary)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LakeshotTheme.elevatedControlFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var microphoneSelectorBox: some View {
        Menu {
            Button("Use Default System Microphone") {
                coordinator.updateSettings {
                    $0.recording.captureMicrophone = true
                    $0.recording.selectedMicrophoneID = nil
                }
            }
            if !coordinator.availableMicrophones.isEmpty {
                Divider()
                ForEach(coordinator.availableMicrophones) { mic in
                    Button(mic.name) {
                        coordinator.updateSettings {
                            $0.recording.captureMicrophone = true
                            $0.recording.selectedMicrophoneID = mic.id
                        }
                    }
                }
            }
            Divider()
            Button("Turn Off Microphone") {
                coordinator.updateSettings { $0.recording.captureMicrophone = false }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: coordinator.settings.recording.captureMicrophone ? "mic.fill" : "mic.slash.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(coordinator.settings.recording.captureMicrophone ? LakeshotTheme.successEmerald : .secondary)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Microphone Voice Input")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(microphoneSummary)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LakeshotTheme.elevatedControlFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var visualEffectsToggleRow: some View {
        HStack(spacing: 6) {
            effectToggleChip(
                title: "Cursor",
                icon: "cursorarrow",
                isActive: coordinator.settings.recording.includeCursor,
                helpText: "Show or hide mouse cursor in video"
            ) {
                coordinator.updateSettings { $0.recording.includeCursor.toggle() }
            }

            effectToggleChip(
                title: "Click Ripple",
                icon: "target",
                isActive: coordinator.settings.recording.animateMouseClicks,
                helpText: "Animate a visible ring whenever you click during recording"
            ) {
                coordinator.updateSettings { $0.recording.animateMouseClicks.toggle() }
            }

            effectToggleChip(
                title: "Keystrokes",
                icon: "keyboard",
                isActive: coordinator.settings.recording.showKeystrokeHUD,
                helpText: "Display live typing & shortcuts banner at the bottom of the screen"
            ) {
                let enabling = !coordinator.settings.recording.showKeystrokeHUD
                coordinator.updateSettings { $0.recording.showKeystrokeHUD = enabling }
                if enabling {
                    coordinator.ensureAccessibilityForKeystrokes()
                }
            }
        }
    }

    private func effectToggleChip(
        title: String,
        icon: String,
        isActive: Bool,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: isActive ? "checkmark.circle.fill" : icon)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(isActive ? LakeshotTheme.accentPrimary : .secondary)
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(isActive ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isActive ? LakeshotTheme.accentPrimary.opacity(0.14) : LakeshotTheme.elevatedControlFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isActive ? LakeshotTheme.accentPrimary : Color.primary.opacity(0.12),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .help(helpText)
    }

    private func compactCaptureButton(
        title: String,
        icon: String,
        hint: String?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LakeshotTheme.accentPrimary)
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer(minLength: 2)
                if let hint {
                    Text(hint)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LakeshotTheme.elevatedControlFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func recordingStartButton(
        title: String,
        subtitle: String,
        icon: String,
        prominent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(prominent ? .white : LakeshotTheme.recordingRed)
                    Text(title)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(prominent ? .white : .primary)
                }
                Text(subtitle)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(prominent ? Color.white.opacity(0.85) : .secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(prominent ? LakeshotTheme.recordingRed : LakeshotTheme.elevatedControlFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        prominent ? Color.white.opacity(0.2) : Color.primary.opacity(0.14),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private var footerSection: some View {
        HStack {
            Button("Permissions Setup") {
                coordinator.openOnboardingWindow()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)

            Spacer()

            Button("Quit Lakeshot") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 2)
    }

    private var systemAudioSummary: String {
        switch coordinator.settings.recording.systemAudioFilter {
        case .muted:
            return "Muted (No Internal Audio)"
        case .entireSystem:
            return "All macOS System Audio"
        case .specificApplication(_, let name):
            return "Only \(name)"
        }
    }

    private var microphoneSummary: String {
        guard coordinator.settings.recording.captureMicrophone else {
            return "Off (Muted)"
        }
        if let id = coordinator.settings.recording.selectedMicrophoneID,
           let match = coordinator.availableMicrophones.first(where: { $0.id == id }) {
            return match.name
        }
        return coordinator.availableMicrophones.first(where: \.isDefault)?.name ?? "System Default Mic"
    }

    private func formattedDuration(_ totalSeconds: Int) -> String {
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}
