# Lakeshot Software Architecture & Performance Engineering

## 1. Architectural Principles

Lakeshot is engineered strictly for **Apple Silicon (`arm64` — M1 and newer)** running **macOS 14.0 (Sonoma)+**. It implements **Modular Clean Architecture** with **Swift 6 Strict Concurrency** to guarantee:

1. **Sub-25 MB Idle Memory & 0.0% Idle CPU:** No retained SwiftUI view trees while idle in the menu bar; overlays are constructed on demand via borderless AppKit `NSPanel` windows and completely destroyed upon dismissal.
2. **Zero-Copy Unified Memory Pipeline:** `ScreenCaptureKit` outputs `CMSampleBuffer` / `CGImage` backed directly by GPU `IOSurface` buffers, avoiding unnecessary CPU byte copies across Retina 4K/5K displays.
3. **Strict Dependency Inversion:** `CoreDomain` has zero dependencies on `AppKit`, `SwiftUI`, `ScreenCaptureKit`, or `AVFoundation`. All macOS frameworks live behind isolated adapter modules injected at the composition root (`LakeshotApp`).
4. **Zero Spaghetti Anti-Patterns:**
   - No `Massive ViewController` or bloated SwiftUI views.
   - No mutable global singletons (`Shared.instance`).
   - All hardware I/O and encoding run inside dedicated Swift `actor` contexts off the `@MainActor`.

---

## 2. Module Graph (`Packages/LakeshotKit`)

```text
LakeshotApp (Executable Target — Composition Root & DI Container)
 └── LakeshotUI (MenuBar, Quick Access NSPanel, Crosshair Overlay, Onboarding, Settings)
      ├── LakeshotDesignSystem (Tokens, Glass Materials, Typography, Motion)
      ├── AnnotationCanvas (Vector Layers, Metal/CoreImage Blur & Pixelate)
      └── CoreDomain (Entities, Use Cases, Port Protocols)
           ▲
           ├── CaptureEngine (ScreenCaptureKit Display, Area, Window & Multi-Window)
           ├── MediaEncoding (AVAssetWriter, VideoToolbox HEVC/H264, Per-App & Mic Audio)
           └── MacSystemBridge (Carbon Global Hotkeys, TCC Permissions, Drag&Drop, AirDrop, Vision OCR)
```

---

## 3. Extreme Performance Strategies

### 3.1 Instant Freeze-Frame Area Selection
When the user triggers `Capture Area`, Lakeshot immediately snapshots the active display texture and queries window bounds (`CGWindowListCopyWindowInfo`) before presenting the full-screen borderless `NSPanel`. Moving the crosshair and rendering the live 120Hz pixel magnifier reads directly from the frozen texture with zero latency—allowing ephemeral menus and tooltips to be captured effortlessly.

### 3.2 Hardware Video & Drift-Free Smart Audio
- **VideoToolbox Hardware Media Engines:** Video encoding targets Apple Silicon hardware encoders (`HEVC` with adaptive bitrate for static presentation slides during long meetings, or `H.264` for universal compatibility).
- **Per-Application Audio Filtering:** `SCContentFilter` + `SCStreamConfiguration.capturesAudio` isolates audio from a target meeting app (e.g., Zoom, Safari, Teams) while excluding system notification chimes.
- **Multi-Microphone & Clock Alignment:** Live `AVCaptureDevice` microphone discovery with input level metering and `CMTime` PTS synchronization prevents audio drift over multi-hour recordings.

### 3.3 Aggressive Memory Reclamation
Upon closing the Quick Access Overlay or Annotation Studio, window controllers release all `CGImage` / `MTLTexture` references and clear `CoreImage` caches so memory immediately returns to macOS.

---

## 4. Apple Developer Signing & Notarization

Lakeshot distributes outside the Mac App Store Sandbox (to allow unrestricted global hotkeys, seamless file Drag & Drop, and instant filesystem export) while maintaining full macOS Gatekeeper trust via:
- **Developer ID Application** code signing with **Hardened Runtime**.
- **Apple Notarization (`notarytool`)** & ticket stapling (`Scripts/notarize.sh`).
- Stable `com.mainlake.lakeshot` code identity so macOS TCC preserves Screen Recording and Microphone permissions across updates.
