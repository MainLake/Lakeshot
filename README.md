# Lakeshot

**Native, ultra-fast, open-source screen capture and screen recording suite for Apple Silicon macOS.**

> [Leer documentación en Español (README.es.md)](README.es.md)

Lakeshot unifies high-precision instant screenshot capture, vector annotation, floating pinned references, and hardware-accelerated screen & per-application audio recording into a single lightweight macOS utility (`< 25 MB` idle RAM, `0.0%` idle CPU).

---

## Key Highlights

- **Apple Silicon Native (`arm64` / M1+):** Built exclusively for macOS 14.0+ using unified-memory zero-copy `IOSurface` pipelines, `ScreenCaptureKit`, Metal, and `VideoToolbox`.
- **Precision Screen Capture:**
  - Instant freeze-frame **Area Selection** with a live pixel magnifier and exact dimensions.
  - **Single Window** & **Multi-Window** composition with optional macOS shadows and alpha transparency.
  - **Fullscreen & Workspace / Multi-Display** instant capture.
  - Offline **Vision OCR** text extraction and floating **Pinned Screenshots**.
- **Annotation Studio:** Fast non-destructive arrows, shapes, step counters, text, emojis, icons, crop, Gaussian blur, pixelation, and smart erase.
- **Screen Recording & Smart Audio:**
  - Hardware-encoded `HEVC` / `H.264` recording via Apple Silicon Media Engines.
  - **Per-Application System Audio** (e.g., record only Zoom, Google Meet, or Safari without capturing background notifications) — no virtual audio drivers needed.
  - Multi-microphone live selection with real-time input meter, Smart Mix default, and optional Multi-Track output.
- **macOS Ecosystem Integration:** Floating Quick Access Thumbnail with native **Drag & Drop**, **AirDrop**, Universal Clipboard, and customizable global Carbon hotkeys.

---

## Architecture Overview

Lakeshot follows **Modular Clean Architecture** enforced with Swift 6 strict concurrency (`Actors`, explicit dependency injection, zero global mutable singletons):

- `CoreDomain` — Pure Swift domain models, use cases, and port protocols.
- `LakeshotDesignSystem` — Refined glass surfaces, typography, color tokens, and fluid motion primitives.
- `CaptureEngine` — `ScreenCaptureKit` zero-copy display, area, single/multi-window capture, and window geometry inspection.
- `MediaEncoding` — `AVAssetWriter` + `VideoToolbox` hardware encoding and multi-source audio routing (`ScreenCaptureKit` app audio + `CoreAudio` microphones).
- `AnnotationCanvas` — Vector annotation layers and GPU-accelerated `CoreImage` / `Metal` privacy filters.
- `MacSystemBridge` — Kernel-level Carbon global hotkeys, TCC permission management, `NSFilePromise` Drag & Drop, AirDrop sharing, and `Vision` OCR.
- `LakeshotUI` — AppKit borderless `NSPanel` overlays (instant launch & aggressive memory teardown) paired with modern SwiftUI settings and onboarding.

Detailed technical documentation:
- English: [docs/en/ARCHITECTURE.md](docs/en/ARCHITECTURE.md)
- Español: [docs/es/ARCHITECTURE.md](docs/es/ARCHITECTURE.md)

---

## Requirements & Building

- **Hardware:** Mac with Apple Silicon (M1, M2, M3, M4 or newer)
- **OS:** macOS 14.0 (Sonoma) or newer
- **Toolchain:** Xcode 16+ / Swift 6.0+ (and optional `xcodegen` to regenerate `Lakeshot.xcodeproj`)

### Build & Run via Terminal

```bash
# Regenerate Xcode project (if project.yml changed)
xcodegen generate

# Build Release / Debug app bundle
xcodebuild -project Lakeshot.xcodeproj -scheme Lakeshot -configuration Debug build

# Run unit tests for Modular Swift Package
swift test --package-path Packages/LakeshotKit
```

---

## Versioning Roadmap

- **`v0.1.0-alpha`** — Modular foundation, Menu Bar experience, Permission Onboarding, Instant Fullscreen / Area (Crosshair + Loupe) / Window capture, Quick Access Floating Overlay, and Settings foundation.
- **`v0.2.0-alpha`** — Visual Window Studio Picker (works even for windows occluded behind full-screen apps), Multi-Window Side-by-Side & Separate ISO Recording for Video Editors, Movable Bottom-Right Quick Preview & Movable Pinned Screenshots with bidirectional return navigation, High-Contrast Solid UI, Interactive Annotation Studio (movable layers + Studio Backdrops), Cursor toggle, Animated Click Ripples, and Live Keystroke/Typing HUD.
- **`v0.5.0-beta` (Current)** — Scrolling Capture, post-recording Trim & GIF export, customizable shortcuts, Open at Login, recent captures history, Auto-Redact, and recording reliability fixes. See [CHANGELOG](CHANGELOG.md).
- **`v1.0.0`** — Signed & Apple-Notarized DMG release + Homebrew Cask.

---

## License

Lakeshot is free and open-source software licensed under the **GNU General Public License v3.0 (GPL-3.0)**. See [LICENSE](LICENSE) for full details.
