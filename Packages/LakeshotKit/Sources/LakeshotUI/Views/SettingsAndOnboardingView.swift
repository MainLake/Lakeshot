import AppKit
import CoreDomain
import LakeshotDesignSystem
import SwiftUI

/// Two-tier Settings UI: Simple Out-of-the-Box defaults + Pro Studio deep hardware, layout & audio controls.
public struct LakeshotSettingsView: View {
    private let coordinator: LakeshotCoordinator
    @State private var isConfirmingHistoryClear = false

    public init(coordinator: LakeshotCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        TabView {
            generalSettingsTab
                .tabItem {
                    Label("General & Preview", systemImage: "sparkles")
                }

            recordingSimpleTab
                .tabItem {
                    Label("Recording & Effects", systemImage: "video.fill")
                }

            proStudioTab
                .tabItem {
                    Label("Pro Studio", systemImage: "cpu.fill")
                }
        }
        .padding(18)
        .frame(width: 630, height: 490)
    }

    private var generalSettingsTab: some View {
        Form {
            Section("Floating Quick Preview & Clipboard") {
                Toggle(
                    "Copy captures to Universal Clipboard automatically",
                    isOn: Binding(
                        get: { coordinator.settings.copyToClipboardAutomatically },
                        set: { val in coordinator.updateSettings { $0.copyToClipboardAutomatically = val } }
                    )
                )

                Toggle(
                    "Show movable Floating Quick Preview after capture",
                    isOn: Binding(
                        get: { coordinator.settings.showQuickAccessOverlay },
                        set: { val in coordinator.updateSettings { $0.showQuickAccessOverlay = val } }
                    )
                )

                Picker(
                    "Default Quick Preview Corner",
                    selection: Binding(
                        get: { coordinator.settings.previewCorner },
                        set: { val in coordinator.updateSettings { $0.previewCorner = val } }
                    )
                ) {
                    ForEach(PreviewCornerPosition.allCases, id: \.self) { corner in
                        Text(corner.displayName).tag(corner)
                    }
                }

                Toggle(
                    "Include macOS window shadow on single/multi-window captures",
                    isOn: Binding(
                        get: { coordinator.settings.includeWindowShadow },
                        set: { val in coordinator.updateSettings { $0.includeWindowShadow = val } }
                    )
                )
            }

            Section("Save Destination Folder") {
                HStack {
                    Text(coordinator.settings.saveDirectoryPath)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer()

                    Button("Choose Folder...") {
                        chooseOutputDirectory()
                    }
                }
            }

            Section("Recent Captures History") {
                Toggle(
                    "Keep recent captures so they can be reopened from the menu",
                    isOn: Binding(
                        get: { coordinator.settings.captureHistoryEnabled },
                        set: { val in coordinator.updateSettings { $0.captureHistoryEnabled = val } }
                    )
                )

                Stepper(
                    "Keep up to \(coordinator.settings.captureHistoryMaxItems) captures",
                    value: Binding(
                        get: { coordinator.settings.captureHistoryMaxItems },
                        set: { val in
                            coordinator.updateSettings { $0.captureHistoryMaxItems = val }
                            coordinator.applyCaptureHistoryLimits()
                        }
                    ),
                    in: 5...100,
                    step: 5
                )
                .disabled(!coordinator.settings.captureHistoryEnabled)

                Stepper(
                    "Remove captures older than \(coordinator.settings.captureHistoryMaxAgeDays) day\(coordinator.settings.captureHistoryMaxAgeDays == 1 ? "" : "s")",
                    value: Binding(
                        get: { coordinator.settings.captureHistoryMaxAgeDays },
                        set: { val in
                            coordinator.updateSettings { $0.captureHistoryMaxAgeDays = val }
                            coordinator.applyCaptureHistoryLimits()
                        }
                    ),
                    in: 1...30
                )
                .disabled(!coordinator.settings.captureHistoryEnabled)

                HStack {
                    Text(
                        coordinator.recentCaptures.isEmpty
                            ? "No captures stored"
                            : "\(coordinator.recentCaptures.count) capture\(coordinator.recentCaptures.count == 1 ? "" : "s") stored on this Mac"
                    )
                    .foregroundStyle(.secondary)

                    Spacer()

                    Button("Clear History…", role: .destructive) {
                        isConfirmingHistoryClear = true
                    }
                    .disabled(coordinator.recentCaptures.isEmpty)
                    .confirmationDialog(
                        "Delete all recent captures?",
                        isPresented: $isConfirmingHistoryClear
                    ) {
                        Button("Delete \(coordinator.recentCaptures.count) Captures", role: .destructive) {
                            coordinator.clearCaptureHistory()
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Captures you already saved to a folder are not affected. This cannot be undone.")
                    }
                }
            }

            Section("Global Shortcuts") {
                HStack {
                    Text("Capture Area (Freeze-Frame + Pixel Loupe)")
                    Spacer()
                    Text("⌃⇧4").font(.system(.body, design: .monospaced))
                }
                HStack {
                    Text("Open Visual Window Capture Studio")
                    Spacer()
                    Text("⌃⇧5").font(.system(.body, design: .monospaced))
                }
                HStack {
                    Text("Capture Fullscreen")
                    Spacer()
                    Text("⌃⇧3").font(.system(.body, design: .monospaced))
                }
                HStack {
                    Text("Start / Stop Screen Recording")
                    Spacer()
                    Text("⌃⇧R").font(.system(.body, design: .monospaced))
                }
            }
        }
        .formStyle(.grouped)
    }

    private var recordingSimpleTab: some View {
        Form {
            Section("Cursor, Clicks & Live Typing Overlay") {
                Toggle(
                    "Include mouse cursor in video recordings",
                    isOn: Binding(
                        get: { coordinator.settings.recording.includeCursor },
                        set: { val in coordinator.updateSettings { $0.recording.includeCursor = val } }
                    )
                )

                Toggle(
                    "Animate click ripple ring whenever clicking",
                    isOn: Binding(
                        get: { coordinator.settings.recording.animateMouseClicks },
                        set: { val in coordinator.updateSettings { $0.recording.animateMouseClicks = val } }
                    )
                )

                HStack {
                    Toggle(
                        "Show live Keystroke & Typing HUD at bottom of screen",
                        isOn: Binding(
                            get: { coordinator.settings.recording.showKeystrokeHUD },
                            set: { val in
                                coordinator.updateSettings { $0.recording.showKeystrokeHUD = val }
                                if val {
                                    coordinator.ensureAccessibilityForKeystrokes()
                                }
                            }
                        )
                    )

                    if coordinator.settings.recording.showKeystrokeHUD && !coordinator.permissionStatus.accessibilityGranted {
                        Button("Authorize Keystrokes") {
                            coordinator.ensureAccessibilityForKeystrokes()
                        }
                        .controlSize(.small)
                    }
                }

                Picker(
                    "Default Keystroke HUD Position (Also Draggable Live)",
                    selection: Binding(
                        get: { coordinator.settings.recording.keystrokeHUDPosition },
                        set: { val in coordinator.updateSettings { $0.recording.keystrokeHUDPosition = val } }
                    )
                ) {
                    ForEach(KeystrokeHUDPosition.allCases, id: \.self) { pos in
                        Text(pos.displayName).tag(pos)
                    }
                }
            }

            Section("Multi-Window Recording Mode (2+ Windows)") {
                Picker(
                    "Multi-Window Video Output",
                    selection: Binding(
                        get: { coordinator.settings.recording.multiWindowOutputMode },
                        set: { val in coordinator.updateSettings { $0.recording.multiWindowOutputMode = val } }
                    )
                ) {
                    ForEach(MultiWindowRecordingOutputMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
            }

            Section("Meetings & Voice Audio") {
                Toggle(
                    "Record Microphone Voice",
                    isOn: Binding(
                        get: { coordinator.settings.recording.captureMicrophone },
                        set: { val in coordinator.updateSettings { $0.recording.captureMicrophone = val } }
                    )
                )

                Picker(
                    "Audio Track Layout",
                    selection: Binding(
                        get: { coordinator.settings.recording.audioMixMode },
                        set: { val in coordinator.updateSettings { $0.recording.audioMixMode = val } }
                    )
                ) {
                    ForEach(AudioTrackMixMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var proStudioTab: some View {
        Form {
            Section("Video Resolution & Quality Control") {
                Picker(
                    "Recording Resolution",
                    selection: Binding(
                        get: { coordinator.settings.recording.resolutionPreset },
                        set: { val in coordinator.updateSettings { $0.recording.resolutionPreset = val } }
                    )
                ) {
                    ForEach(RecordingResolutionPreset.allCases, id: \.self) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }

                if coordinator.settings.recording.resolutionPreset == .customDimensions {
                    HStack(spacing: 12) {
                        Text("Custom Max Bounds (px):")
                            .font(.system(size: 12, weight: .medium))

                        TextField(
                            "Width",
                            value: Binding(
                                get: { coordinator.settings.recording.customMaxWidth },
                                set: { val in coordinator.updateSettings { $0.recording.customMaxWidth = max(320, min(7680, val)) } }
                            ),
                            format: .number
                        )
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 86)

                        Text("×")

                        TextField(
                            "Height",
                            value: Binding(
                                get: { coordinator.settings.recording.customMaxHeight },
                                set: { val in coordinator.updateSettings { $0.recording.customMaxHeight = max(240, min(4320, val)) } }
                            ),
                            format: .number
                        )
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 86)
                    }
                }

                Picker(
                    "Bitrate / Quality Profile",
                    selection: Binding(
                        get: { coordinator.settings.recording.qualityPreset },
                        set: { val in coordinator.updateSettings { $0.recording.qualityPreset = val } }
                    )
                ) {
                    ForEach(RecordingQualityPreset.allCases, id: \.self) { q in
                        Text(q.displayName).tag(q)
                    }
                }

                Picker(
                    "Video Container File Format",
                    selection: Binding(
                        get: { coordinator.settings.recording.containerFormat },
                        set: { val in coordinator.updateSettings { $0.recording.containerFormat = val } }
                    )
                ) {
                    ForEach(VideoContainerFormat.allCases, id: \.self) { fmt in
                        Text(fmt.displayName).tag(fmt)
                    }
                }
            }

            Section("Apple Silicon VideoToolbox Hardware Encoder") {
                Picker(
                    "Hardware Video Codec",
                    selection: Binding(
                        get: { coordinator.settings.recording.codec },
                        set: { val in coordinator.updateSettings { $0.recording.codec = val } }
                    )
                ) {
                    ForEach(HardwareVideoCodec.allCases, id: \.self) { codec in
                        Text(codec.displayName).tag(codec)
                    }
                }

                Picker(
                    "Target Frame Rate",
                    selection: Binding(
                        get: { coordinator.settings.recording.framesPerSecond },
                        set: { val in coordinator.updateSettings { $0.recording.framesPerSecond = val } }
                    )
                ) {
                    Text("15 FPS (Static Presentations & Ultra-Long Calls)").tag(15)
                    Text("24 FPS (Cinematic)").tag(24)
                    Text("30 FPS (Meetings & Maximum Battery)").tag(30)
                    Text("60 FPS (Smooth UI Demos & Motion — Default)").tag(60)
                    Text("120 FPS (ProMotion Display Capture)").tag(120)
                }
            }

            Section("Still Image Pipeline") {
                Picker(
                    "Image Export Format",
                    selection: Binding(
                        get: { coordinator.settings.defaultImageFormat },
                        set: { val in coordinator.updateSettings { $0.defaultImageFormat = val } }
                    )
                ) {
                    ForEach(ImageExportFormat.allCases, id: \.self) { fmt in
                        Text(fmt.displayName).tag(fmt)
                    }
                }

                Slider(
                    value: Binding(
                        get: { coordinator.settings.quickOverlayDurationSeconds },
                        set: { val in coordinator.updateSettings { $0.quickOverlayDurationSeconds = val } }
                    ),
                    in: 4...20,
                    step: 1
                ) {
                    Text("Quick Preview Auto-Hide (\(Int(coordinator.settings.quickOverlayDurationSeconds))s)")
                }
            }
        }
        .formStyle(.grouped)
    }

    private func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Destination"
        if panel.runModal() == .OK, let selectedURL = panel.url {
            coordinator.updateSettings {
                $0.saveDirectoryPath = selectedURL.path
            }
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
                    Text("Native, open-source screenshots & multi-window recorder for Apple Silicon.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            permissionStepRow(
                step: "1",
                title: "Screen & System Audio Capture (Required)",
                subtitle: "Enables Retina screenshots, hidden-window picker, and per-app audio.",
                isGranted: coordinator.permissionStatus.screenCaptureGranted,
                buttonTitle: "Grant Screen Access"
            ) {
                coordinator.requestScreenPermission()
            }

            permissionStepRow(
                step: "2",
                title: "Microphone Voice Input (Recommended)",
                subtitle: "Records your voice alongside Zoom, Meet, or system audio.",
                isGranted: coordinator.permissionStatus.microphoneGranted,
                buttonTitle: "Grant Microphone"
            ) {
                coordinator.requestMicrophonePermission()
            }

            permissionStepRow(
                step: "3",
                title: "Accessibility for Keystroke HUD (Optional)",
                subtitle: "Only needed if you enable live typing & shortcut display during videos.",
                isGranted: coordinator.permissionStatus.accessibilityGranted,
                buttonTitle: "Enable Keystrokes"
            ) {
                coordinator.ensureAccessibilityForKeystrokes()
            }

            Spacer()

            HStack {
                Button("Refresh Status") {
                    Task { await coordinator.refreshSystemContext() }
                }

                Spacer()

                Button("Start Using Lakeshot") {
                    onDone()
                }
                .buttonStyle(.borderedProminent)
                .tint(LakeshotTheme.accentPrimary)
            }
        }
        .padding(24)
        .frame(width: 540, height: 460)
        .task {
            await coordinator.refreshSystemContext()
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
