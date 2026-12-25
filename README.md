# Lakeshot

![The Lakeshot menu and its annotation editor](docs/images/hero.png)

**Free, open-source screenshots and screen recording for Macs with Apple Silicon.**

> [Leer en español (README.es.md)](README.es.md)

Lakeshot lives in the menu bar. It captures areas, windows, long pages and whole displays, lets you mark them up, and records your screen with the sound of a single app. It uses about 25 MB of memory while idle.

**Current version: [v0.5.0-beta](https://github.com/MainLake/Lakeshot/releases/tag/v0.5.0-beta)**. It is a beta, so expect some rough edges. See the [changelog](CHANGELOG.md).

---

## Install

You need a Mac with Apple Silicon (M1 or newer) and macOS 14 Sonoma or newer.

1. Download the DMG from the [v0.5.0-beta release](https://github.com/MainLake/Lakeshot/releases/tag/v0.5.0-beta).
2. Open it and drag Lakeshot to Applications.
3. Open Lakeshot and allow the permissions it asks for.

The app is signed with a Developer ID and notarized by Apple, so it opens without security workarounds.

| Permission | Needed for |
|---|---|
| Screen & System Audio Recording | Screenshots and recordings (required) |
| Microphone | Recording your voice (optional) |
| Accessibility | Showing the keys you press in a recording (optional) |

---

## Shortcuts

| Action | Default |
|---|---|
| Capture full screen | `⌃⇧3` |
| Capture area | `⌃⇧4` |
| Capture window | `⌃⇧5` |
| Scrolling capture | `⌃⇧S` |
| Copy text from the screen | `⌃⇧T` |
| Start or stop recording | `⌃⇧R` |
| Record area | `⌃⇧E` |

You can change them all in **Settings → Shortcuts**.

---

## Features

### Screenshots
- **Area**, on a frozen screen, with a magnifier and exact dimensions.
- **Window**, even behind full-screen apps, with or without its shadow.
- **Multiple windows**, arranged together in one image.
- **Scrolling capture**, which joins a long page into one tall image.
- **Full screen** or **all displays** in one image.
- **Copy Text** reads the text in any area, on your Mac and without a connection.

### After a capture
- A floating preview to copy, edit, pin, save, send by AirDrop, or drag into another app.
- **Pinned captures** stay above your other windows. You can move, resize and fade them.
- **Recent captures** in the menu: 20 captures for 7 days by default. You can change the limits, clear them or turn them off.

### Annotation Studio

![The annotation editor with a covered email, a highlighted price and numbered steps](docs/images/editor.png)

- Arrows, boxes, circles, marker, numbered steps, text, emoji and crop.
- Blur, pixelate and erase.
- **Auto-Redact** finds emails, phone numbers, card numbers, IP addresses, passwords and access keys, and covers them with a solid box. Check the result before sharing: it can miss something.
- Background frames, and undo and redo for every change.

### Screen recording
- Full screen, an area, one window, or several windows as one video, separate files, or both.
- **Sound from everything, a single app, or nothing**, with no extra audio drivers.
- Your choice of microphone, mixed with the system sound or on its own track.
- HEVC or H.264 with hardware encoding, up to native resolution and 120 fps, as MOV or MP4.
- Optional countdown, pointer, click highlights and on-screen keys.
- **Trim** without quality loss and **export to GIF** when you finish.

### Known limits
- Recordings cannot be paused.
- Click highlights and on-screen keys work in full-screen and area recordings, not in window recordings.
- The app's interface is in English.

---

## Privacy

Captures, text recognition and Auto-Redact all stay on your Mac. Lakeshot has no accounts or analytics and makes no network connections of its own.

---

## Build from source

You need Xcode 16 or newer (Swift 6). [XcodeGen](https://github.com/yonaskolb/XcodeGen) is only needed if you change `project.yml` or build the DMG.

```bash
# Regenerate the Xcode project (only if project.yml changed)
xcodegen generate

# Build the app
xcodebuild -project Lakeshot.xcodeproj -scheme Lakeshot -configuration Debug build

# Run the tests
swift test --package-path Packages/LakeshotKit
```

To build the DMG in `build/`:

```bash
./Scripts/build_and_notarize.sh
```

Without extra settings the DMG is not signed with a Developer ID. To sign and notarize it, set `DEVELOPER_ID_APP` and `NOTARY_KEYCHAIN_PROFILE` as explained at the top of the script.

The app icon and the images on this page are drawn with code. To redraw them:

```bash
./Scripts/make_brand_assets.sh
```

---

## Architecture

The code is a Swift package (`Packages/LakeshotKit`) with a small app target (`App/`), written in Swift 6 with strict concurrency.

| Module | What it does |
|---|---|
| `CoreDomain` | Models, use cases and protocols, with no interface code |
| `LakeshotDesignSystem` | Colors, typography and shared styles |
| `CaptureEngine` | Screenshots and scrolling capture with ScreenCaptureKit |
| `MediaEncoding` | Recording, audio, trim and GIF export |
| `AnnotationCanvas` | Annotation editor and image filters |
| `MacSystemBridge` | Shortcuts, permissions, clipboard, history and text recognition |
| `LakeshotUI` | Menu, floating panels, settings and onboarding |

More detail in [docs/en/ARCHITECTURE.md](docs/en/ARCHITECTURE.md).

---

## Roadmap

- **v0.5.0-beta (current):** scrolling capture, trim and GIF export, custom shortcuts, recent captures, Auto-Redact, and a signed and notarized DMG.
- **v1.0.0:** stable release and Homebrew Cask.

---

## License

Lakeshot is free software under the **GNU General Public License v3.0**. See [LICENSE](LICENSE).
