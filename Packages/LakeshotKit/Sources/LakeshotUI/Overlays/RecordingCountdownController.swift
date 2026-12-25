import AppKit
import LakeshotDesignSystem
import Observation
import SwiftUI

/// "3, 2, 1" shown before a recording starts. Click it, or repeat the shortcut, to cancel.
@MainActor
final class RecordingCountdownController {
    private var panel: NSPanel?
    private var task: Task<Bool, Never>?

    var isRunning: Bool { task != nil }

    /// - Parameter region: area to center the countdown on, in global AppKit coordinates.
    /// - Returns: false when the user cancelled.
    func run(seconds: Int, over region: CGRect) async -> Bool {
        guard seconds > 0 else { return true }
        cancel()

        let model = CountdownModel(remaining: seconds)
        let size = CGSize(width: 180, height: 180)
        let panel = NSPanel(
            contentRect: CGRect(
                x: region.midX - size.width / 2, y: region.midY - size.height / 2,
                width: size.width, height: size.height
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: CountdownView(model: model) { [weak self] in self?.cancel() })
        panel.orderFrontRegardless()
        self.panel = panel

        let task = Task { @MainActor in
            while model.remaining > 0 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return false }
                model.remaining -= 1
            }
            return true
        }
        self.task = task
        let finished = await task.value
        close()
        return finished
    }

    func cancel() {
        task?.cancel()
    }

    private func close() {
        task = nil
        panel?.contentView = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

@MainActor
@Observable
private final class CountdownModel {
    var remaining: Int

    init(remaining: Int) {
        self.remaining = remaining
    }
}

private struct CountdownView: View {
    let model: CountdownModel
    let onCancel: () -> Void

    var body: some View {
        Button(action: onCancel) {
            VStack(spacing: 2) {
                Text("\(max(1, model.remaining))")
                    .font(.system(size: 74, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("Click to cancel")
                    .font(.system(size: 11, weight: .medium))
                    .opacity(0.8)
            }
            .foregroundStyle(.white)
            .frame(width: 150, height: 150)
            .background(Circle().fill(Color.black.opacity(0.78)))
            .overlay(Circle().strokeBorder(LakeshotTheme.recordingRed, lineWidth: 4))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel("Recording starts in \(max(1, model.remaining)) seconds. Click to cancel.")
    }
}
