import AppKit
import CoreDomain
import LakeshotDesignSystem
import MacSystemBridge
import SwiftUI

/// Sleek, tactile Menu Bar control center unifying Shottr-speed captures and CleanShot-grade recording.
public struct MenuBarPopoverView: View {
    private let coordinator: LakeshotCoordinator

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
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(LakeshotTheme.accentPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(LakeshotTheme.accentPrimary.opacity(0.12))
                    )
            }

            captureSection

            Divider().opacity(0.5)

            recordingSection

            Divider().opacity(0.5)

            footerSection
        }
        .padding(14)
        .frame(width: 326)
        .task {
            await coordinator.refreshSystemContext()
        }
    }

    private var headerSection: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LakeshotTheme.brandGradient)
                    .frame(width: 28, height: 28)

                Image(systemName: "camera.aperture")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text("Lakeshot")
                        .font(.system(size: 14, weight: .bold))
                    Text("v0.1-alpha")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(LakeshotTheme.accentPrimary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill(LakeshotTheme.accentPrimary.opacity(0.14))
                        )
                }
                Text("Apple Silicon Native Suite")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                coordinator.openSettingsWindow()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.primary.opacity(0.07)))
            }
            .buttonStyle(.plain)
            .help("Settings & Pro Studio")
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
                    Text("Screen Permission Needed")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Click to enable instant capture & app audio")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.orange.opacity(0.14))
            )
        }
        .buttonStyle(.plain)
    }

    private var captureSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("SCREEN CAPTURE")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            LakeshotActionPill(
                title: "Capture Area",
                systemImage: "viewfinder",
                shortcutHint: GlobalHotkeyAction.captureArea.shortcutLabel,
                isProminent: true
            ) {
                coordinator.startInteractiveCapture(mode: .area)
            }

            LakeshotActionPill(
                title: "Capture Window",
                systemImage: "macwindow",
                shortcutHint: GlobalHotkeyAction.captureWindow.shortcutLabel
            ) {
                coordinator.startInteractiveCapture(mode: .singleWindow)
            }

            LakeshotActionPill(
                title: "Capture Multiple Windows",
                systemImage: "macwindow.on.rectangle"
            ) {
                coordinator.startInteractiveCapture(mode: .multiWindow)
            }

            LakeshotActionPill(
                title: "Capture Fullscreen",
                systemImage: "display",
                shortcutHint: GlobalHotkeyAction.captureFullscreen.shortcutLabel
            ) {
                coordinator.triggerFullscreenCapture()
            }

            LakeshotActionPill(
                title: "Capture Text (Offline OCR)",
                systemImage: "text.viewfinder"
            ) {
                coordinator.triggerAreaOCRCapture()
            }
        }
    }

    private var recordingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("SCREEN & MEETING RECORDER")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(coordinator.settings.recording.codec == .hevc ? "HEVC · \(coordinator.settings.recording.framesPerSecond)fps" : "H.264 · \(coordinator.settings.recording.framesPerSecond)fps")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)

            if coordinator.isRecordingVideo {
                Button {
                    coordinator.stopActiveRecording()
                } label: {
                    HStack {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 8, height: 8)
                        Text("Stop Recording (\(formattedDuration(coordinator.recordingElapsedSeconds)))")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                        Spacer()
                        Text("⌃⇧R")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(LakeshotTheme.recordingRed)
                    )
                }
                .buttonStyle(.plain)
            } else {
                VStack(spacing: 6) {
                    appAudioPickerRow
                    microphonePickerRow

                    HStack(spacing: 6) {
                        Button {
                            coordinator.toggleScreenRecording(areaSelectionFirst: false)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "record.circle.fill")
                                    .foregroundStyle(LakeshotTheme.recordingRed)
                                Text("Record Fullscreen")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(LakeshotTheme.recordingRed.opacity(0.14))
                            )
                        }
                        .buttonStyle(.plain)

                        Button {
                            coordinator.toggleScreenRecording(areaSelectionFirst: true)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "rectangle.dashed.badge.record")
                                Text("Area / App")
                                    .font(.system(size: 12.5, weight: .medium))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(0.07))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var appAudioPickerRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(LakeshotTheme.accentPrimary)
                .frame(width: 16)

            Menu {
                Button("Entire System Audio (Default)") {
                    coordinator.updateSettings { $0.recording.systemAudioFilter = .entireSystem }
                }
                Button("Muted (No Internal Audio)") {
                    coordinator.updateSettings { $0.recording.systemAudioFilter = .muted }
                }
                if !coordinator.runningApplications.isEmpty {
                    Divider()
                    Text("Isolate Single App Audio:")
                    ForEach(coordinator.runningApplications) { app in
                        Button(app.name) {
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
                HStack {
                    Text(systemAudioSummary)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                }
            }
            .menuStyle(.borderlessButton)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private var microphonePickerRow: some View {
        HStack(spacing: 8) {
            Button {
                coordinator.updateSettings { $0.recording.captureMicrophone.toggle() }
            } label: {
                Image(systemName: coordinator.settings.recording.captureMicrophone ? "mic.fill" : "mic.slash.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(coordinator.settings.recording.captureMicrophone ? LakeshotTheme.successEmerald : .secondary)
                    .frame(width: 16)
            }
            .buttonStyle(.plain)

            Menu {
                Button("System Default Microphone") {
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
                Button("Disable Microphone") {
                    coordinator.updateSettings { $0.recording.captureMicrophone = false }
                }
            } label: {
                HStack {
                    Text(microphoneSummary)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                }
            }
            .menuStyle(.borderlessButton)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private var footerSection: some View {
        HStack {
            Button("Permissions Guide") {
                coordinator.openOnboardingWindow()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)

            Spacer()

            Button("Quit Lakeshot") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }

    private var systemAudioSummary: String {
        switch coordinator.settings.recording.systemAudioFilter {
        case .muted:
            return "Internal Audio: Muted"
        case .entireSystem:
            return "Audio: All System Audio"
        case .specificApplication(_, let name):
            return "App Only: \(name)"
        }
    }

    private var microphoneSummary: String {
        guard coordinator.settings.recording.captureMicrophone else {
            return "Microphone: Off"
        }
        if let id = coordinator.settings.recording.selectedMicrophoneID,
           let match = coordinator.availableMicrophones.first(where: { $0.id == id }) {
            return "Mic: \(match.name)"
        }
        let defaultName = coordinator.availableMicrophones.first(where: \.isDefault)?.name ?? "Default Mic"
        return "Mic: \(defaultName)"
    }

    private func formattedDuration(_ totalSeconds: Int) -> String {
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}
