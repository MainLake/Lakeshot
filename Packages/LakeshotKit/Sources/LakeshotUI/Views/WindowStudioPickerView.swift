import AppKit
import CoreDomain
import LakeshotDesignSystem
import SwiftUI

/// Visual Mission-Control-style Window Picker solving fullscreen occlusion for both Screenshots and Multi-Window Recording.
public struct WindowStudioPickerView: View {
    public enum IntentMode: Sendable {
        case screenshot(allowMultiple: Bool)
        case videoRecording
    }

    public enum PickerDecision: Sendable {
        case captureSingleWindow(UInt32)
        case captureMultipleWindows(windowIDs: [UInt32], layout: MultiWindowLayoutStyle)
        case recordSingleWindow(UInt32, resolution: RecordingResolutionPreset)
        case recordMultipleWindows(
            windowIDs: [UInt32],
            layout: MultiWindowLayoutStyle,
            outputMode: MultiWindowRecordingOutputMode,
            resolution: RecordingResolutionPreset
        )
        case fallbackToOnScreenCrosshair
        case cancel
    }

    private let intent: IntentMode
    private let initialWindows: [WindowDescriptor]
    private let defaultOutputMode: MultiWindowRecordingOutputMode
    private let onRefresh: () async -> [WindowDescriptor]
    private let onDecide: (PickerDecision) -> Void

    @State private var windows: [WindowDescriptor]
    @State private var selectedIDs: [UInt32] = []
    @State private var searchQuery: String = ""
    @State private var allowMultiSelect: Bool
    @State private var layoutStyle: MultiWindowLayoutStyle = .sideBySide
    @State private var recordingOutputMode: MultiWindowRecordingOutputMode
    @State private var recordingResolution: RecordingResolutionPreset
    @State private var isRefreshing = false

    public init(
        intent: IntentMode,
        windows: [WindowDescriptor],
        defaultOutputMode: MultiWindowRecordingOutputMode = .composedSingleVideo,
        defaultResolution: RecordingResolutionPreset = .nativeRetina,
        onRefresh: @escaping () async -> [WindowDescriptor],
        onDecide: @escaping (PickerDecision) -> Void
    ) {
        self.intent = intent
        self.initialWindows = windows
        self.defaultOutputMode = defaultOutputMode
        self.onRefresh = onRefresh
        self.onDecide = onDecide
        self._windows = State(initialValue: windows)
        self._recordingOutputMode = State(initialValue: defaultOutputMode)
        self._recordingResolution = State(initialValue: defaultResolution)

        switch intent {
        case .screenshot(let allowMultiple):
            self._allowMultiSelect = State(initialValue: allowMultiple)
        case .videoRecording:
            self._allowMultiSelect = State(initialValue: true)
        }
    }

    private var filteredWindows: [WindowDescriptor] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return windows }
        return windows.filter {
            $0.ownerName.localizedCaseInsensitiveContains(trimmed) ||
            $0.title.localizedCaseInsensitiveContains(trimmed)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .background(LakeshotTheme.panelBackground)

            Divider()

            if filteredWindows.isEmpty {
                emptyStateView
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [
                            GridItem(.adaptive(minimum: 245, maximum: 320), spacing: 14)
                        ],
                        spacing: 14
                    ) {
                        ForEach(filteredWindows) { win in
                            windowCard(for: win)
                        }
                    }
                    .padding(18)
                }
                .background(Color(nsColor: .underPageBackgroundColor))
            }

            Divider()

            bottomActionStudioBar
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .background(LakeshotTheme.panelBackground)
        }
        .frame(minWidth: 860, minHeight: 580)
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(headerTitle)
                        .font(.system(size: 17, weight: .bold))
                    Text(headerSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    onDecide(.fallbackToOnScreenCrosshair)
                } label: {
                    Label("Pick on Screen Instead", systemImage: "viewfinder")
                }
                .help("Use traditional on-screen hover crosshair")

                Button {
                    Task {
                        isRefreshing = true
                        windows = await onRefresh()
                        isRefreshing = false
                    }
                } label: {
                    Label(isRefreshing ? "Refreshing..." : "Refresh Windows", systemImage: "arrow.clockwise")
                }
                .disabled(isRefreshing)
            }

            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Filter by app name or window title...", text: $searchQuery)
                        .textFieldStyle(.plain)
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

                Toggle("Select Multiple Windows", isOn: $allowMultiSelect)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .onChange(of: allowMultiSelect) { _, isMulti in
                        if !isMulti, selectedIDs.count > 1, let first = selectedIDs.first {
                            selectedIDs = [first]
                        }
                    }

                if selectedIDs.count >= 2 {
                    Button {
                        selectedIDs.reverse()
                    } label: {
                        Label("Swap Window Order", systemImage: "arrow.left.arrow.right")
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func windowCard(for win: WindowDescriptor) -> some View {
        let selectionIndex = selectedIDs.firstIndex(of: win.id)
        let isSelected = selectionIndex != nil

        return Button {
            handleCardClick(windowID: win.id)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.black.opacity(0.22))

                        if let thumb = win.thumbnail {
                            Image(decorative: thumb, scale: 1.0)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .padding(4)
                        } else {
                            Image(systemName: "macwindow")
                                .font(.system(size: 32))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(height: 145)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    if let idx = selectionIndex {
                        Text(allowMultiSelect ? "Window #\(idx + 1)" : "Selected")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(LakeshotTheme.accentPrimary))
                            .padding(8)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(win.ownerName)
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Spacer()

                        Text("\(Int(win.frame.width))×\(Int(win.frame.height))")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    Text(win.title.isEmpty ? "Active Application Window" : win.title)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LakeshotTheme.panelBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? LakeshotTheme.accentPrimary : Color.primary.opacity(0.14),
                        lineWidth: isSelected ? 2.5 : 1
                    )
            )
            .shadow(color: .black.opacity(isSelected ? 0.18 : 0.08), radius: 8, x: 0, y: 4)
        }
        .buttonStyle(.plain)
    }

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Image(systemName: "macwindow.badge.plus")
                .font(.system(size: 38))
                .foregroundStyle(.secondary)
            Text("No matching open windows found")
                .font(.system(size: 14, weight: .semibold))
            Text("Open an application window or clear the search filter above.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bottomActionStudioBar: some View {
        VStack(spacing: 10) {
            if selectedIDs.count >= 2 {
                HStack(spacing: 16) {
                    Picker("Arrangement:", selection: $layoutStyle) {
                        switch intent {
                        case .screenshot:
                            ForEach(MultiWindowLayoutStyle.allCases, id: \.self) { style in
                                Text(style.displayName).tag(style)
                            }
                        case .videoRecording:
                            Text(MultiWindowLayoutStyle.sideBySide.displayName).tag(MultiWindowLayoutStyle.sideBySide)
                            Text(MultiWindowLayoutStyle.topAndBottom.displayName).tag(MultiWindowLayoutStyle.topAndBottom)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 420)

                    if case .videoRecording = intent {
                        Picker("Video Files:", selection: $recordingOutputMode) {
                            ForEach(MultiWindowRecordingOutputMode.allCases, id: \.self) { mode in
                                Text(mode.shortTitle).tag(mode)
                            }
                        }
                        .frame(maxWidth: 340)
                    }

                    Spacer()
                }
            }

            HStack {
                Button("Cancel") {
                    onDecide(.cancel)
                }
                .keyboardShortcut(.cancelAction)

                Text(selectionSummaryText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 8)

                Spacer()

                if case .videoRecording = intent {
                    Picker("Resolution:", selection: $recordingResolution) {
                        ForEach(RecordingResolutionPreset.allCases.filter { $0 != .customDimensions }, id: \.self) { res in
                            Text(res.shortBadge).tag(res)
                        }
                    }
                    .frame(width: 165)
                }

                Button {
                    confirmAction()
                } label: {
                    Label(primaryButtonTitle, systemImage: primaryButtonIcon)
                        .padding(.horizontal, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(isVideoIntent ? LakeshotTheme.recordingRed : LakeshotTheme.accentPrimary)
                .disabled(selectedIDs.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var isVideoIntent: Bool {
        if case .videoRecording = intent { return true }
        return false
    }

    private var headerTitle: String {
        switch intent {
        case .screenshot:
            return allowMultiSelect ? "Select Windows to Capture & Arrange" : "Select a Window to Capture"
        case .videoRecording:
            return "Select 1 or Multiple Windows to Record"
        }
    }

    private var headerSubtitle: String {
        switch intent {
        case .screenshot:
            return "Works even for windows hidden behind full-screen or maximized apps. Click 1 or multiple cards below."
        case .videoRecording:
            return "Pick 1 window for isolated recording, or 2+ windows for Side-by-Side Studio video or Separate ISO files for video editors."
        }
    }

    private var selectionSummaryText: String {
        if selectedIDs.isEmpty {
            return "Click a window card above to select it"
        }
        if selectedIDs.count == 1 {
            return "1 window selected (isolated from overlapping windows)"
        }
        return "\(selectedIDs.count) windows selected in order (#1 → #\(selectedIDs.count))"
    }

    private var primaryButtonTitle: String {
        switch intent {
        case .screenshot:
            return selectedIDs.count >= 2 ? "Capture \(selectedIDs.count) Arranged Windows" : "Capture Selected Window"
        case .videoRecording:
            return selectedIDs.count >= 2 ? "Start Multi-Window Recording (\(selectedIDs.count))" : "Start Window Recording"
        }
    }

    private var primaryButtonIcon: String {
        isVideoIntent ? "record.circle.fill" : "camera.fill"
    }

    private func handleCardClick(windowID: UInt32) {
        if !allowMultiSelect {
            selectedIDs = [windowID]
            confirmAction()
            return
        }

        if let idx = selectedIDs.firstIndex(of: windowID) {
            selectedIDs.remove(at: idx)
        } else {
            selectedIDs.append(windowID)
        }
    }

    private func confirmAction() {
        guard !selectedIDs.isEmpty else { return }
        switch intent {
        case .screenshot:
            if selectedIDs.count == 1, let single = selectedIDs.first {
                onDecide(.captureSingleWindow(single))
            } else {
                onDecide(.captureMultipleWindows(windowIDs: selectedIDs, layout: layoutStyle))
            }
        case .videoRecording:
            if selectedIDs.count == 1, let single = selectedIDs.first {
                onDecide(.recordSingleWindow(single, resolution: recordingResolution))
            } else {
                onDecide(.recordMultipleWindows(
                    windowIDs: selectedIDs,
                    layout: layoutStyle == .originalScreenPositions ? .sideBySide : layoutStyle,
                    outputMode: recordingOutputMode,
                    resolution: recordingResolution
                ))
            }
        }
    }
}
