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
/// Keeps zero SwiftUI view trees alive while idle in the menu bar; instantiates popover content on demand
/// and tears it down upon close to stay under 25 MB idle RAM.
@MainActor
final class LakeshotAppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var container: DependencyContainer!
    private var statusItem: NSStatusItem!
    private var popover: NSPopover?

    func applicationDidFinishLaunching(_ notification: Notification) {
        container = DependencyContainer()
        container.coordinator.onDismissMenuPopover = { [weak self] in
            self?.popover?.performClose(nil)
        }
        setupStatusBarItem()
        observeRecordingBadge()
    }

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: "Lakeshot")
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeading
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

        let newPopover = NSPopover()
        newPopover.behavior = .transient
        newPopover.animates = true
        newPopover.delegate = self
        newPopover.contentSize = NSSize(width: 356, height: 560)
        newPopover.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(coordinator: container.coordinator)
        )
        self.popover = newPopover
        newPopover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
    }

    func popoverDidClose(_ notification: Notification) {
        // Release SwiftUI hosting tree immediately upon popover close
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
        guard let button = statusItem?.button else { return }
        if isRecording {
            let mins = elapsed / 60
            let secs = elapsed % 60
            let image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")
            let config = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
            button.image = image?.withSymbolConfiguration(config)
            button.title = String(format: " %02d:%02d", mins, secs)
        } else {
            let image = NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: "Lakeshot")
            image?.isTemplate = true
            button.image = image
            button.title = ""
        }
    }
}
