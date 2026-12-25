import AppKit
import Foundation

/// Formats the macOS Menu Bar recording counter using tabular monospaced figures (`tnum`)
/// and fixed NSStatusItem dimensions so the menu bar icon and digits never shift or jitter.
public enum RecordingBadgeFormatter {
    public static let idleStatusItemLength: CGFloat = 28.0
    public static let recordingStatusItemLength: CGFloat = 76.0
    public static let recordingHoursStatusItemLength: CGFloat = 94.0

    public static func statusItemLength(forElapsedSeconds elapsed: Int, isRecording: Bool) -> CGFloat {
        guard isRecording else { return idleStatusItemLength }
        return elapsed >= 3600 ? recordingHoursStatusItemLength : recordingStatusItemLength
    }

    /// `75` -> `01:15`, `3675` -> `1:01:15`
    public static func clock(_ elapsedSeconds: Int) -> String {
        let clamped = max(0, elapsedSeconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let seconds = clamped % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%02d:%02d", minutes, seconds)
    }

    public static func attributedTimerTitle(elapsedSeconds: Int) -> NSAttributedString {
        let raw = " " + clock(elapsedSeconds)

        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        return NSAttributedString(
            string: raw,
            attributes: [
                .font: font,
                .baselineOffset: -0.5
            ]
        )
    }
}
