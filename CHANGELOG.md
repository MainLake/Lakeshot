# Changelog

## v0.5.1-beta (2026-12-25)

### Added
- Lakeshot has its own app icon and menu bar symbol.

## v0.5.0-beta (2026-12-25)

### Added
- Scrolling Capture: stitches a scrolled region into one tall image.
- Recording card with lossless Trim and GIF export.
- Customizable global shortcuts and Open at Login.
- Recent captures history, stored on this Mac with count and age limits. It can be turned off or cleared in Settings.
- Auto-Redact for sensitive data in the Annotation Studio.
- Visible error messages when a capture, copy, save, or recording fails.
- Several displays: area, window, OCR and recording selections can start on any connected display, and "All" captures the whole desktop in one image.
- Undo and Redo in the Annotation Studio now cover moves, color changes, deletions, and Reset.
- Countdown of 3 or 5 seconds before recording. Click it or repeat the shortcut to cancel.
- A red frame shows the area being recorded. It is not part of the video.
- Shortcuts for Copy Text (⌃⇧T), Scrolling Capture (⌃⇧S) and Record Area (⌃⇧E).
- Short on-screen messages confirm copies and explain errors.
- Click the preview to edit it, and click a recording's thumbnail to play it.
- The editor asks before discarding annotations.
- Setup detects permissions as soon as they are granted and can reopen Lakeshot.
- Standard shortcuts such as ⌘C, ⌘V, ⌘W and ⌘, work in every window.

### Changed
- Settings are grouped into General, Shortcuts, Recording, and Video Quality.
- Menus open from anywhere in their box and mark the current choice.
- The list of apps for audio recording only shows regular apps.

### Fixed
- The sound setting is respected, and "Back to Preview" works when previews are turned off.
- Saved and pasted Retina captures open at the size they had on screen.
- Copy Text reads accents, symbols and web addresses correctly, keeps the order of close lines, and works on 5K/6K displays and tall scrolling captures, where it found little or nothing.
- Auto-Redact also finds data in 5K/6K and tall captures.
- The buttons of the preview card respond when the capture is tall. Its thumbnail was covering them.
- Long error messages fit inside their card.
- Repeated quick ⌘Z presses in the editor are no longer lost.
- Windows, cards, and the menu fit the display in use, from small laptops to large monitors, and avoid the notch.
- Panels return to a visible place when a display is disconnected or changes resolution.
- Window captures with shadow keep full resolution. They were scaled down and looked blurry.
- Recordings of a still screen have the right length.
- If the recorded display or window disappears, the recording stops and the video is saved.
- Quitting while recording closes the video file first.
- Macs without a microphone can record; the microphone permission is requested before recording.
- A capture that macOS never answers ends with an error instead of waiting forever.
- Per-application audio no longer lets other applications into the recording.
- Starting or stopping twice in a row can no longer corrupt a recording session.
- Window captures use the scale and position of the display that owns the window.
- Settings and Onboarding windows release their memory when closed.
- Dragging annotations no longer re-renders the whole image for each pointer event.
- Dragging an annotation against an edge no longer squashes it.
- Drag & Drop temporary files are deleted at the next launch.
- Settings survive app updates.
