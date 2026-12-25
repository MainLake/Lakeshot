import AppKit
import LakeshotUI
import Observation
import SwiftUI

@main
struct LakeshotMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = LakeshotAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

/// Lightweight AppKit Menu Bar agent.
/// Uses dynamic `preferredContentSize` on NSHostingController so NSPopover always fits its SwiftUI content
/// edge-to-edge with zero top clipping and zero empty bottom space in both idle and recording states.
@MainActor
final class LakeshotAppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var container: DependencyContainer!
    private var statusItem: NSStatusItem!
    private var popover: NSPopover?
    private var lastIsRecordingState: Bool?

    private lazy var idleMenuIcon: NSImage? = {
        let img = NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: "Lakeshot")
        img?.isTemplate = true
        return img
    }()

    private lazy var recordingMenuIcon: NSImage? = {
        let img = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")
        let config = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
        return img?.withSymbolConfiguration(config)
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        container = DependencyContainer()
        container.coordinator.onDismissMenuPopover = { [weak self] in
            self?.popover?.performClose(nil)
        }
        NSApp.mainMenu = MainMenu.make(coordinator: container.coordinator)
        setupStatusBarItem()
        observeRecordingBadge()
    }

    /// Quitting, logging out or shutting down closes the video file first; otherwise it could not be opened.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let coordinator = container?.coordinator else { return .terminateNow }
        if coordinator.hasUnsavedAnnotations {
            coordinator.confirmDiscardingAnnotations { discard in
                if discard { sender.terminate(nil) }
            }
            return .terminateCancel
        }
        guard coordinator.hasUnfinishedRecording else { return .terminateNow }
        Task { @MainActor in
            await coordinator.finishRecordingBeforeTermination()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: RecordingBadgeFormatter.idleStatusItemLength)
        if let button = item.button {
            button.image = idleMenuIcon
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(toggleStatusPopover(_:))
        }
        self.statusItem = item
    }

    @objc private func toggleStatusPopover(_ sender: AnyObject?) {
        if let activePopover = popover, activePopover.isShown {
            activePopover.performClose(sender)
            return
        }

        guard let button = statusItem.button else { return }

        let hostingController = NSHostingController(
            rootView: MenuBarPopoverView(
                coordinator: container.coordinator,
                // Room for the popover arrow and a small margin above the bottom edge.
                maxHeight: (button.window?.screen ?? NSScreen.main).map { $0.visibleFrame.height - 24 } ?? .infinity
            )
        )
        // Automatically sync NSPopover height to exact SwiftUI intrinsic size (idle vs recording)
        hostingController.sizingOptions = [.preferredContentSize]

        let newPopover = NSPopover()
        newPopover.behavior = .transient
        newPopover.animates = true
        newPopover.delegate = self
        newPopover.contentViewController = hostingController
        self.popover = newPopover
        newPopover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
    }

    func popoverDidClose(_ notification: Notification) {
        popover?.contentViewController = nil
        popover = nil
    }

    private func observeRecordingBadge() {
        withObservationTracking {
            let isRecording = container.coordinator.isRecordingVideo
            let elapsed = container.coordinator.recordingElapsedSeconds
            updateStatusButton(isRecording: isRecording, elapsed: elapsed)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeRecordingBadge()
            }
        }
    }

    private func updateStatusButton(isRecording: Bool, elapsed: Int) {
        guard let item = statusItem, let button = item.button else { return }

        let targetLength = RecordingBadgeFormatter.statusItemLength(
            forElapsedSeconds: elapsed,
            isRecording: isRecording
        )
        if item.length != targetLength {
            item.length = targetLength
        }

        // Only swap button image & position when recording state actually transitions
        if lastIsRecordingState != isRecording {
            lastIsRecordingState = isRecording
            if isRecording {
                button.image = recordingMenuIcon
                button.imagePosition = .imageLeading
            } else {
                button.image = idleMenuIcon
                button.imagePosition = .imageOnly
                button.title = ""
            }
        }

        if isRecording {
            button.attributedTitle = RecordingBadgeFormatter.attributedTimerTitle(elapsedSeconds: elapsed)
        }
    }
}
