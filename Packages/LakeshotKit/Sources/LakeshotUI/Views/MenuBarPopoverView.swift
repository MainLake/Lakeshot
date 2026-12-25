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

    private let maxHeight: CGFloat

    /// - Parameter maxHeight: height available below the menu bar. Taller content scrolls instead of being cut off.
    public init(coordinator: LakeshotCoordinator, maxHeight: CGFloat = .infinity) {
        self.coordinator = coordinator
        self.maxHeight = maxHeight
    }

    public var body: some View {
        CappedHeightLayout(maxHeight: maxHeight) {
            ScrollView(.vertical) { menuContent }
                .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: 356)
        .background(LakeshotTheme.panelBackground)
        .task {
            await coordinator.refreshSystemContext()
        }
    }

    private var menuContent: some View {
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
                Text("Screenshots & Screen Recorder")
                    .font(.system(size: 11))
                    .lineLimit(1)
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
                    Text("Needed for screenshots and recordings")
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
                subtitle: "Drag over any part of the screen",
                systemImage: "viewfinder",
                shortcutHint: coordinator.shortcutLabel(for: .captureArea),
                isProminent: true
            ) {
                coordinator.startAreaCapture()
            }

            LakeshotActionPill(
                title: "Capture Window",
                subtitle: "Even behind full-screen apps",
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

                compactCaptureButton(title: "Scrolling", icon: "arrow.down.to.line.compact", hint: coordinator.shortcutLabel(for: .captureScrolling)) {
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
                .help("Capture the display under the pointer")

                if coordinator.hasMultipleDisplays {
                    compactCaptureButton(title: "All Displays", icon: "display.2", hint: nil) {
                        coordinator.triggerAllDisplaysCapture()
                    }
                    .help("Capture every connected display in one image")
                } else {
                    copyTextButton
                }
            }

            if coordinator.hasMultipleDisplays { copyTextButton }
        }
    }

    private var copyTextButton: some View {
        compactCaptureButton(
            title: "Copy Text", icon: "text.viewfinder", hint: coordinator.shortcutLabel(for: .captureText)
        ) {
            coordinator.triggerAreaOCRCapture()
        }
        .help("Select an area and copy the text in it")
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

                Text(RecordingBadgeFormatter.clock(coordinator.recordingElapsedSeconds))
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
                Text("SCREEN RECORDING")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                // Resolution, frame rate and container are shown in the row below.
                Text(coordinator.settings.recording.codec == .hevc ? "HEVC" : "H.264")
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
                        title: "Windows",
                        subtitle: "One or several",
                        icon: "rectangle.split.2x1",
                        prominent: false
                    ) {
                        coordinator.openWindowRecordingPicker()
                    }

                    recordingStartButton(
                        title: "Area",
                        subtitle: coordinator.shortcutLabel(for: .recordArea),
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
                Picker("Resolution", selection: Binding(
                    get: { coordinator.settings.recording.resolutionPreset },
                    set: { preset in
                        coordinator.updateSettings { $0.recording.resolutionPreset = preset }
                        if preset == .customDimensions { coordinator.openSettingsWindow() }
                    }
                )) {
                    ForEach(RecordingResolutionPreset.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                optionLabel(icon: "aspectratio.fill", title: "Resolution", value: resolutionSummaryLabel)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Resolution")
            .accessibilityValue(resolutionSummaryLabel)

            Menu {
                Picker("Frame Rate", selection: recording(\.framesPerSecond)) {
                    ForEach(RecordingConfiguration.supportedFrameRates, id: \.self) { Text("\($0) FPS").tag($0) }
                }
                .pickerStyle(.inline)
                Picker("Quality", selection: recording(\.qualityPreset)) {
                    ForEach(RecordingQualityPreset.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.inline)
                Picker("File Format", selection: recording(\.containerFormat)) {
                    ForEach(VideoContainerFormat.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                optionLabel(icon: "speedometer", title: "FPS & Format", value: "\(coordinator.settings.recording.framesPerSecond) FPS · \(coordinator.settings.recording.containerFormat.rawValue.uppercased())")
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("FPS & Format")
            .accessibilityValue("\(coordinator.settings.recording.framesPerSecond) FPS · \(coordinator.settings.recording.containerFormat.rawValue.uppercased())")
            .frame(width: 156)
        }
    }

    private enum MicrophoneChoice: Hashable {
        case off, systemDefault, device(String)
    }

    private var microphoneChoice: Binding<MicrophoneChoice> {
        Binding(
            get: {
                let recording = coordinator.settings.recording
                guard recording.captureMicrophone else { return .off }
                return recording.selectedMicrophoneID.map(MicrophoneChoice.device) ?? .systemDefault
            },
            set: { choice in
                coordinator.updateSettings {
                    $0.recording.captureMicrophone = choice != .off
                    if case .device(let id) = choice { $0.recording.selectedMicrophoneID = id }
                    if choice == .systemDefault { $0.recording.selectedMicrophoneID = nil }
                }
            }
        )
    }

    private func recording<Value>(_ keyPath: WritableKeyPath<RecordingConfiguration, Value> & Sendable) -> Binding<Value> {
        Binding(
            get: { coordinator.settings.recording[keyPath: keyPath] },
            set: { value in coordinator.updateSettings { $0.recording[keyPath: keyPath] = value } }
        )
    }

    private var resolutionSummaryLabel: String {
        let rec = coordinator.settings.recording
        if rec.resolutionPreset == .customDimensions {
            return "\(rec.customMaxWidth)×\(rec.customMaxHeight)"
        }
        return rec.resolutionPreset.shortBadge
    }

    /// Box that opens a menu. The whole box is clickable, not only its text.
    private func optionLabel(
        icon: String, title: String, value: String, iconColor: Color = LakeshotTheme.accentPrimary
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(iconColor)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 12, weight: .semibold))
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
        .contentShape(Rectangle())
    }

    private var appAudioSelectorBox: some View {
        Menu {
            Picker("Record Sound From", selection: recording(\.systemAudioFilter)) {
                Text("Everything").tag(SystemAudioFilter.entireSystem)
                Text("Nothing").tag(SystemAudioFilter.muted)
                Divider()
                ForEach(coordinator.runningApplications) { app in
                    Text("Only \(app.name)")
                        .tag(SystemAudioFilter.specificApplication(bundleIdentifier: app.id, displayName: app.name))
                }
            }
            .pickerStyle(.inline)
        } label: {
            optionLabel(icon: coordinator.settings.recording.systemAudioFilter == .muted ? "speaker.slash.fill" : "speaker.wave.2.fill", title: "System Audio", value: systemAudioSummary)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("System Audio")
        .accessibilityValue(systemAudioSummary)
    }

    private var microphoneSelectorBox: some View {
        Menu {
            Picker("Microphone", selection: microphoneChoice) {
                Text("Off").tag(MicrophoneChoice.off)
                Text("System Default").tag(MicrophoneChoice.systemDefault)
                Divider()
                ForEach(coordinator.availableMicrophones) { Text($0.name).tag(MicrophoneChoice.device($0.id)) }
            }
            .pickerStyle(.inline)
        } label: {
            optionLabel(icon: coordinator.settings.recording.captureMicrophone ? "mic.fill" : "mic.slash.fill", title: "Microphone", value: microphoneSummary, iconColor: coordinator.settings.recording.captureMicrophone ? LakeshotTheme.successEmerald : .secondary)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Microphone")
        .accessibilityValue(microphoneSummary)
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
                title: "Clicks",
                icon: "target",
                isActive: coordinator.settings.recording.animateMouseClicks,
                helpText: "Animate a visible ring whenever you click during recording"
            ) {
                coordinator.updateSettings { $0.recording.animateMouseClicks.toggle() }
            }

            effectToggleChip(
                title: "Keys",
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

            let countdown = coordinator.settings.recording.countdownSeconds
            effectToggleChip(
                title: countdown == 0 ? "Timer" : "\(countdown) sec",
                icon: "timer",
                isActive: countdown > 0,
                helpText: "Countdown before recording: off, 3 or 5 seconds"
            ) {
                let options = RecordingConfiguration.supportedCountdowns
                let next = ((options.firstIndex(of: countdown) ?? -1) + 1) % options.count
                coordinator.updateSettings { $0.recording.countdownSeconds = options[next] }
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
                    .lineLimit(1)
                Spacer(minLength: 2)
                if let hint {
                    Text(hint)
                        .font(.system(size: 10.5, weight: .medium))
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
            Button("Permissions") {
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
            return "Off"
        case .entireSystem:
            return "All sounds"
        case .specificApplication(_, let name):
            return "Only \(name)"
        }
    }

    private var microphoneSummary: String {
        guard coordinator.settings.recording.captureMicrophone else {
            return "Off"
        }
        if let id = coordinator.settings.recording.selectedMicrophoneID,
           let match = coordinator.availableMicrophones.first(where: { $0.id == id }) {
            return match.name
        }
        return coordinator.availableMicrophones.first(where: \.isDefault)?.name ?? "System Default Mic"
    }
}

/// Gives a scroll view the height of its content, limited to `maxHeight`.
struct CappedHeightLayout: Layout {
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let natural = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: natural.width, height: min(natural.height, maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
