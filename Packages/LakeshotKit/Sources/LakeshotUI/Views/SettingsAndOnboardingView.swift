import AppKit
import CoreDomain
import LakeshotDesignSystem
import SwiftUI

/// Two-tier Settings UI: Simple Out-of-the-Box defaults + Pro Studio deep hardware & audio controls.
public struct LakeshotSettingsView: View {
    private let coordinator: LakeshotCoordinator

    public init(coordinator: LakeshotCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        TabView {
            generalSettingsTab
                .tabItem {
                    Label("General", systemImage: "sparkles")
                }

            recordingSimpleTab
                .tabItem {
                    Label("Audio & Video", systemImage: "video.fill")
                }

            proStudioTab
                .tabItem {
                    Label("Pro Studio", systemImage: "cpu.fill")
                }
        }
        .padding(18)
        .frame(width: 600, height: 440)
    }

    private var generalSettingsTab: some View {
        Form {
            Section("Quick Workflow (Out-of-the-Box)") {
                Toggle(
                    "Copy captures to Universal Clipboard automatically",
                    isOn: Binding(
                        get: { coordinator.settings.copyToClipboardAutomatically },
                        set: { val in coordinator.updateSettings { $0.copyToClipboardAutomatically = val } }
                    )
                )

                Toggle(
                    "Show Floating Quick Access Thumbnail (Drag & Drop, AirDrop, Pin)",
                    isOn: Binding(
                        get: { coordinator.settings.showQuickAccessOverlay },
                        set: { val in coordinator.updateSettings { $0.showQuickAccessOverlay = val } }
                    )
                )

                Toggle(
                    "Include native macOS shadow on single/multi-window captures",
                    isOn: Binding(
                        get: { coordinator.settings.includeWindowShadow },
                        set: { val in coordinator.updateSettings { $0.includeWindowShadow = val } }
                    )
                )
            }

            Section("Save Destination") {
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

            Section("Global Carbon Hotkeys (0% Idle CPU)") {
                HStack {
                    Text("Capture Area (Freeze-Frame + Loupe)")
                    Spacer()
                    Text("⌃⇧4").font(.system(.body, design: .monospaced))
                }
                HStack {
                    Text("Capture Single / Multi Window")
                    Spacer()
                    Text("⌃⇧5").font(.system(.body, design: .monospaced))
                }
                HStack {
                    Text("Capture Fullscreen")
                    Spacer()
                    Text("⌃⇧3").font(.system(.body, design: .monospaced))
                }
                HStack {
                    Text("Start / Stop Screen & Meeting Recording")
                    Spacer()
                    Text("⌃⇧R").font(.system(.body, design: .monospaced))
                }
            }
        }
        .formStyle(.grouped)
    }

    private var recordingSimpleTab: some View {
        Form {
            Section("Meetings & Conferences Audio") {
                Toggle(
                    "Record Microphone Voice",
                    isOn: Binding(
                        get: { coordinator.settings.recording.captureMicrophone },
                        set: { val in coordinator.updateSettings { $0.recording.captureMicrophone = val } }
                    )
                )

                Picker(
                    "Audio Output Mode",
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

            Section("Visual Aids") {
                Toggle(
                    "Highlight cursor clicks during recording",
                    isOn: Binding(
                        get: { coordinator.settings.recording.highlightCursorClicks },
                        set: { val in coordinator.updateSettings { $0.recording.highlightCursorClicks = val } }
                    )
                )
            }
        }
        .formStyle(.grouped)
    }

    private var proStudioTab: some View {
        Form {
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
                    Text("30 FPS (Long Meetings & Maximum Battery)").tag(30)
                    Text("60 FPS (Smooth UI Demos & Motion)").tag(60)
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
                    in: 3...15,
                    step: 1
                ) {
                    Text("Quick Overlay Timeout (\(Int(coordinator.settings.quickOverlayDurationSeconds))s)")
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

/// Visual 3-step onboarding guiding users through macOS Screen Capture & Microphone TCC permissions effortlessly.
public struct OnboardingView: View {
    private let coordinator: LakeshotCoordinator
    private let onDone: () -> Void

    public init(coordinator: LakeshotCoordinator, onDone: @escaping () -> Void) {
        self.coordinator = coordinator
        self.onDone = onDone
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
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
                    Text("Native, open-source screenshots & meeting recorder for Apple Silicon.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            permissionStepRow(
                step: "1",
                title: "Screen & System Audio Capture",
                subtitle: "Required for screenshots, window isolation, and per-app audio recording.",
                isGranted: coordinator.permissionStatus.screenCaptureGranted,
                buttonTitle: "Grant Screen Access"
            ) {
                coordinator.requestScreenPermission()
            }

            permissionStepRow(
                step: "2",
                title: "Microphone Input (Optional)",
                subtitle: "Enable voice capture alongside internal app audio during meetings.",
                isGranted: coordinator.permissionStatus.microphoneGranted,
                buttonTitle: "Grant Microphone"
            ) {
                coordinator.requestMicrophonePermission()
            }

            permissionStepRow(
                step: "3",
                title: "Ready Out of the Box",
                subtitle: "Use ⌃⇧4 for Area, ⌃⇧5 for Windows, ⌃⇧R for Recording, or click the Menu Bar icon.",
                isGranted: true,
                buttonTitle: "Ready"
            ) {}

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
        .frame(width: 520, height: 420)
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
                .fill(Color.primary.opacity(0.04))
        )
    }
}
