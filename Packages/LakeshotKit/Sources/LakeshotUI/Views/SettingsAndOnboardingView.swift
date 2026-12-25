import AppKit
import CoreDomain
import LakeshotDesignSystem
import SwiftUI

/// Settings grouped by task: everyday capture options, shortcuts, recording, and video quality.
public struct LakeshotSettingsView: View {
    private let coordinator: LakeshotCoordinator
    @State private var isConfirmingHistoryClear = false

    public init(coordinator: LakeshotCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        TabView {
            generalTab.tabItem { Label("General", systemImage: "gearshape") }
            shortcutsTab.tabItem { Label("Shortcuts", systemImage: "keyboard") }
            recordingTab.tabItem { Label("Recording", systemImage: "video") }
            videoQualityTab.tabItem { Label("Video Quality", systemImage: "slider.horizontal.3") }
        }
        .formStyle(.grouped)
        .padding(18)
        .frame(minWidth: 560, idealWidth: 630, minHeight: 380, idealHeight: 490)
    }

    /// Reads and saves one setting.
    private func setting<Value>(_ keyPath: WritableKeyPath<LakeshotSettings, Value> & Sendable) -> Binding<Value> {
        Binding(
            get: { coordinator.settings[keyPath: keyPath] },
            set: { value in coordinator.updateSettings { $0[keyPath: keyPath] = value } }
        )
    }

    private var generalTab: some View {
        Form {
            Section("After a Capture") {
                Toggle("Copy to the clipboard", isOn: setting(\.copyToClipboardAutomatically))
                Toggle("Play a sound", isOn: setting(\.playCaptureSound))
                Toggle(isOn: setting(\.showQuickAccessOverlay)) {
                    Text("Show a floating preview")
                    Text("When off, captures are saved to your folder right away.")
                }
                Picker("Preview position", selection: setting(\.previewCorner)) {
                    ForEach(PreviewCornerPosition.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .disabled(!coordinator.settings.showQuickAccessOverlay)
                Picker("Hide preview", selection: setting(\.quickOverlayDurationSeconds)) {
                    ForEach(previewDurations, id: \.self) { seconds in
                        Text("After \(Int(seconds)) seconds").tag(seconds)
                    }
                    Text("Only when I close it").tag(0.0)
                }
                .disabled(!coordinator.settings.showQuickAccessOverlay)
            }

            Section("Images") {
                Picker("Format", selection: setting(\.defaultImageFormat)) {
                    ForEach(ImageExportFormat.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                Toggle("Include the shadow in window captures", isOn: setting(\.includeWindowShadow))
            }

            Section("Save To") {
                HStack {
                    Text((coordinator.settings.saveDirectoryPath as NSString).abbreviatingWithTildeInPath)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(coordinator.settings.saveDirectoryPath)
                    Spacer()
                    Button("Open") { coordinator.revealSaveFolder() }
                    Button("Choose…") { chooseOutputDirectory() }
                }
            }

            historySection

            LaunchAtLoginSettingsSection(coordinator: coordinator)
        }
    }

    /// The offered values plus the saved one, which older versions let the user pick freely.
    private var previewDurations: [Double] {
        Set([5, 9, 15, 30, coordinator.settings.quickOverlayDurationSeconds]).filter { $0 > 0 }.sorted()
    }

    private var historySection: some View {
        Section("Recent Captures") {
            Toggle("Keep recent captures in the menu", isOn: setting(\.captureHistoryEnabled))

            Stepper(
                "Keep up to \(coordinator.settings.captureHistoryMaxItems) captures",
                value: setting(\.captureHistoryMaxItems), in: 5...100, step: 5
            )
            .disabled(!coordinator.settings.captureHistoryEnabled)
            .onChange(of: coordinator.settings.captureHistoryMaxItems) { coordinator.applyCaptureHistoryLimits() }

            Stepper(
                "Remove after \(coordinator.settings.captureHistoryMaxAgeDays) day\(coordinator.settings.captureHistoryMaxAgeDays == 1 ? "" : "s")",
                value: setting(\.captureHistoryMaxAgeDays), in: 1...30
            )
            .disabled(!coordinator.settings.captureHistoryEnabled)
            .onChange(of: coordinator.settings.captureHistoryMaxAgeDays) { coordinator.applyCaptureHistoryLimits() }

            HStack {
                Text(
                    coordinator.recentCaptures.isEmpty
                        ? "No captures stored"
                        : "\(coordinator.recentCaptures.count) capture\(coordinator.recentCaptures.count == 1 ? "" : "s") stored on this Mac"
                )
                .foregroundStyle(.secondary)

                Spacer()

                Button("Clear…", role: .destructive) {
                    isConfirmingHistoryClear = true
                }
                .disabled(coordinator.recentCaptures.isEmpty)
                .confirmationDialog("Delete all recent captures?", isPresented: $isConfirmingHistoryClear) {
                    Button("Delete All", role: .destructive) { coordinator.clearCaptureHistory() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Captures you already saved to a folder are not affected. This cannot be undone.")
                }
            }
        }
    }

    private var shortcutsTab: some View {
        Form { GlobalShortcutsSettingsSection(coordinator: coordinator) }
    }

    private var recordingTab: some View {
        Form {
            Section("On Screen") {
                Picker("Countdown before recording", selection: setting(\.recording.countdownSeconds)) {
                    ForEach(RecordingConfiguration.supportedCountdowns, id: \.self) { seconds in
                        Text(seconds == 0 ? "Off" : "\(seconds) seconds").tag(seconds)
                    }
                }
                Toggle("Show the pointer", isOn: setting(\.recording.includeCursor))
                Toggle(isOn: setting(\.recording.animateMouseClicks)) {
                    Text("Highlight clicks")
                    Text("For full screen and area recordings.")
                }
                Toggle(isOn: Binding(
                    get: { coordinator.settings.recording.showKeystrokeHUD },
                    set: { value in
                        coordinator.updateSettings { $0.recording.showKeystrokeHUD = value }
                        if value { coordinator.ensureAccessibilityForKeystrokes() }
                    }
                )) {
                    Text("Show the keys I press")
                    Text("For full screen and area recordings. Needs the Accessibility permission.")
                }
                if coordinator.settings.recording.showKeystrokeHUD {
                    if !coordinator.permissionStatus.accessibilityGranted {
                        HStack {
                            Label("Accessibility permission is off, so keys are not shown.", systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                            Spacer()
                            Button("Allow…") { coordinator.ensureAccessibilityForKeystrokes() }
                                .controlSize(.small)
                        }
                    }
                    Picker("Position of the keys", selection: setting(\.recording.keystrokeHUDPosition)) {
                        ForEach(KeystrokeHUDPosition.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                }
            }

            Section("Audio") {
                Toggle("Record the microphone", isOn: setting(\.recording.captureMicrophone))
                Picker("Audio tracks", selection: setting(\.recording.audioMixMode)) {
                    ForEach(AudioTrackMixMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            }

            Section("Several Windows") {
                Picker("Save as", selection: setting(\.recording.multiWindowOutputMode)) {
                    ForEach(MultiWindowRecordingOutputMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            }
        }
    }

    private var videoQualityTab: some View {
        Form {
            Section("Picture") {
                Picker("Resolution", selection: setting(\.recording.resolutionPreset)) {
                    ForEach(RecordingResolutionPreset.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                if coordinator.settings.recording.resolutionPreset == .customDimensions {
                    LabeledContent("Largest size (pixels)") {
                        HStack(spacing: 6) {
                            dimensionField("Width", \.recording.customMaxWidth, 320...7680)
                            Text("×")
                            dimensionField("Height", \.recording.customMaxHeight, 240...4320)
                        }
                    }
                }
                Picker("Frame rate", selection: setting(\.recording.framesPerSecond)) {
                    ForEach(RecordingConfiguration.supportedFrameRates, id: \.self) { Text("\($0) FPS").tag($0) }
                }
                Picker("Quality", selection: setting(\.recording.qualityPreset)) {
                    ForEach(RecordingQualityPreset.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            }

            Section("File") {
                Picker("Format", selection: setting(\.recording.containerFormat)) {
                    ForEach(VideoContainerFormat.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                Picker("Codec", selection: setting(\.recording.codec)) {
                    ForEach(HardwareVideoCodec.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            }
        }
    }

    private func dimensionField(
        _ title: String, _ keyPath: WritableKeyPath<LakeshotSettings, Int> & Sendable, _ range: ClosedRange<Int>
    ) -> some View {
        TextField(title, value: Binding(
            get: { coordinator.settings[keyPath: keyPath] },
            set: { value in
                coordinator.updateSettings { $0[keyPath: keyPath] = min(max(value, range.lowerBound), range.upperBound) }
            }
        ), format: .number.grouping(.never))
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .frame(width: 76)
    }

    private func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: coordinator.settings.saveDirectoryPath, isDirectory: true)
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            coordinator.updateSettings { $0.saveDirectoryPath = url.path }
        }
    }
}

/// Visual onboarding guiding users through macOS Screen Capture, Microphone, and optional Accessibility permissions.
public struct OnboardingView: View {
    private let coordinator: LakeshotCoordinator
    private let onDone: () -> Void

    public init(coordinator: LakeshotCoordinator, onDone: @escaping () -> Void) {
        self.coordinator = coordinator
        self.onDone = onDone
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LakeshotTheme.brandGradient)
                        .frame(width: 48, height: 48)
                    Image(systemName: "camera.aperture")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Welcome to Lakeshot")
                        .font(.system(size: 20, weight: .bold))
                    Text("Screenshots and screen recording, always in your menu bar.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            permissionStepRow(
                step: "1",
                title: "Screen & System Audio (Required)",
                subtitle: "To take screenshots and record the screen.",
                isGranted: coordinator.permissionStatus.screenCaptureGranted,
                buttonTitle: "Allow…"
            ) {
                coordinator.requestScreenPermission()
            }

            permissionStepRow(
                step: "2",
                title: "Microphone (Optional)",
                subtitle: "To record your voice.",
                isGranted: coordinator.permissionStatus.microphoneGranted,
                buttonTitle: "Allow…"
            ) {
                coordinator.requestMicrophonePermission()
            }

            permissionStepRow(
                step: "3",
                title: "Accessibility (Optional)",
                subtitle: "To show the keys you press in your recordings.",
                isGranted: coordinator.permissionStatus.accessibilityGranted,
                buttonTitle: "Allow…"
            ) {
                coordinator.ensureAccessibilityForKeystrokes()
            }

            Spacer()

            HStack(spacing: 10) {
                if coordinator.permissionStatus.screenCaptureGranted {
                    Label("Click \(Image(systemName: "camera.aperture")) in the menu bar, or press \(coordinator.shortcutLabel(for: .captureArea))", systemImage: "lightbulb")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Start Using Lakeshot", action: onDone)
                        .buttonStyle(.borderedProminent)
                        .tint(LakeshotTheme.accentPrimary)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Text("Turned it on in System Settings and still not active? Reopen Lakeshot.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Later", action: onDone)
                    Button("Reopen Lakeshot") { coordinator.relaunch() }
                }
            }
        }
        .padding(24)
        .frame(width: 540, height: 400)
        .task {
            // Permissions change in System Settings, so keep looking while this window is open.
            while !Task.isCancelled {
                await coordinator.refreshPermissionStatus()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func permissionStepRow(
        step: String,
        title: String,
        subtitle: String,
        isGranted: Bool,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(isGranted ? LakeshotTheme.successEmerald.opacity(0.18) : LakeshotTheme.accentPrimary.opacity(0.15))
                    .frame(width: 30, height: 30)
                if isGranted {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(LakeshotTheme.successEmerald)
                } else {
                    Text(step)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(LakeshotTheme.accentPrimary)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if !isGranted {
                Button(buttonTitle, action: action)
                    .controlSize(.small)
            } else {
                Text("Active")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LakeshotTheme.successEmerald)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LakeshotTheme.elevatedControlFill)
        )
    }
}
