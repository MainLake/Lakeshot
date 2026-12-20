# Changelog

## v0.5.0-beta (unreleased)

### Added
- Scrolling Capture: stitches a scrolled region into one tall image.
- Recording card with lossless Trim and GIF export.
- Customizable global shortcuts and Open at Login.
- Recent captures history, stored on this Mac with count and age limits. It can be turned off or cleared in Settings.
- Auto-Redact for sensitive data in the Annotation Studio.
- Visible error messages when a capture, copy, save, or recording fails.

### Fixed
- Per-application audio no longer lets other applications into the recording.
- Starting or stopping twice in a row can no longer corrupt a recording session.
- Window captures use the scale and position of the display that owns the window.
- Settings and Onboarding windows release their memory when closed.
- Dragging annotations no longer re-renders the whole image for each pointer event.
- Dragging an annotation against an edge no longer squashes it.
- Drag & Drop temporary files are deleted at the next launch.
- Settings survive app updates.
