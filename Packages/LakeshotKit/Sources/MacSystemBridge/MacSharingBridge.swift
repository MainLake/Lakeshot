import AppKit
import Foundation

/// Deep macOS ecosystem sharing helpers (AirDrop, Share Sheet, Finder Reveal, Text Clipboard).
@MainActor
public enum MacSharingBridge {
    public static func shareViaAirDrop(fileURL: URL) {
        if let airDrop = NSSharingService(named: .sendViaAirDrop),
           airDrop.canPerform(withItems: [fileURL]) {
            airDrop.perform(withItems: [fileURL])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        }
    }

    public static func presentSystemSharePicker(for items: [Any], relativeTo view: NSView) {
        let picker = NSSharingServicePicker(items: items)
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    public static func copyTextToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// Puts the file itself on the clipboard so it can be pasted into Finder, Mail, Slack, etc.
    public static func copyFileToClipboard(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
    }

    public static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
