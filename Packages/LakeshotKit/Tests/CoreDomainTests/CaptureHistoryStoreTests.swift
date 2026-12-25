import AppKit
import CoreDomain
import CoreGraphics
import Foundation
import ImageIO
import LakeshotUI
import MacSystemBridge
import SwiftUI
import Testing

@Suite("Capture history store")
struct CaptureHistoryStoreTests {
    private static let referenceNow = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Store

    @Test("Adds captures and lists them newest first with image, thumbnail and index on disk")
    func addAndListNewestFirst() throws {
        let folder = try Self.makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Self.makeStore(in: folder)

        let oldest = Self.makeArtifact(minutesAgo: 30, width: 640, height: 400)
        let newest = Self.makeArtifact(minutesAgo: 1, mode: .singleWindow)
        let middle = Self.makeArtifact(minutesAgo: 10, mode: .activeDisplay)
        for artifact in [oldest, newest, middle] {
            try store.add(artifact, replacing: nil, limits: CaptureHistoryLimits())
        }

        let listed = store.entries()
        #expect(listed.map(\.id) == [newest.id, middle.id, oldest.id])
        #expect(listed[0].mode == .singleWindow)
        #expect(listed[2].pixelWidth == 640 && listed[2].pixelHeight == 400)
        #expect(listed[2].suggestedFilename == oldest.suggestedFilename)

        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("index.json").path))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(oldest.id.uuidString).png").path))

        let thumbnailURL = try #require(store.thumbnailFileURL(id: oldest.id))
        let thumbnailSource = try #require(CGImageSourceCreateWithURL(thumbnailURL as CFURL, nil))
        let thumbnail = try #require(CGImageSourceCreateImageAtIndex(thumbnailSource, 0, nil))
        #expect(max(thumbnail.width, thumbnail.height) == FileCaptureHistoryStore.thumbnailMaxPixelSize)

        let restored = try #require(store.loadArtifact(id: oldest.id))
        #expect(restored.id == oldest.id)
        #expect(restored.pixelWidth == 640 && restored.pixelHeight == 400)
        #expect(restored.mode == .area)
        #expect(restored.capturedAt == oldest.capturedAt)

        // A second instance over the same folder reads the persisted index.
        #expect(Self.makeStore(in: folder).entries() == listed)
    }

    @Test("Prunes down to the configured item count, deleting the oldest files")
    func prunesByCount() throws {
        let folder = try Self.makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Self.makeStore(in: folder)
        let limits = CaptureHistoryLimits(maxItems: 3, maxAgeDays: 7)

        let artifacts = (0..<5).map { Self.makeArtifact(minutesAgo: 50 - $0 * 10) }
        for artifact in artifacts {
            try store.add(artifact, replacing: nil, limits: limits)
        }

        #expect(store.entries().map(\.id) == artifacts.suffix(3).reversed().map(\.id))
        #expect(Self.captureFileCount(in: folder) == 6)
        #expect(store.loadArtifact(id: artifacts[0].id) == nil)
        #expect(store.thumbnailFileURL(id: artifacts[0].id) == nil)

        // Lowering the limit later prunes on demand as well.
        store.prune(limits: CaptureHistoryLimits(maxItems: 1, maxAgeDays: 7))
        #expect(store.entries().map(\.id) == [artifacts[4].id])
        #expect(Self.captureFileCount(in: folder) == 2)
    }

    @Test("Prunes captures older than the configured age when adding and at startup")
    func prunesByAge() throws {
        let folder = try Self.makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let limits = CaptureHistoryLimits(maxItems: 20, maxAgeDays: 7)

        let stale = Self.makeArtifact(minutesAgo: 8 * 24 * 60)
        let recent = Self.makeArtifact(minutesAgo: 6 * 24 * 60)
        // Written without pruning pressure: a generous age limit keeps both.
        let seeding = Self.makeStore(in: folder)
        try seeding.add(stale, replacing: nil, limits: CaptureHistoryLimits(maxItems: 20, maxAgeDays: 30))
        try seeding.add(recent, replacing: nil, limits: CaptureHistoryLimits(maxItems: 20, maxAgeDays: 30))
        #expect(seeding.entries().count == 2)

        // Startup prune on a fresh instance drops the 8-day-old capture.
        let store = Self.makeStore(in: folder)
        store.prune(limits: limits)
        #expect(store.entries().map(\.id) == [recent.id])
        #expect(Self.captureFileCount(in: folder) == 2)

        // Adding prunes too: two days later the 6-day-old capture has aged out.
        let later = Self.makeStore(in: folder, now: Self.referenceNow.addingTimeInterval(2 * 86_400))
        let fresh = Self.makeArtifact(minutesAgo: -2 * 24 * 60)
        try later.add(fresh, replacing: nil, limits: limits)
        #expect(later.entries().map(\.id) == [fresh.id])
    }

    @Test("Deletes single entries and clears everything without touching foreign files")
    func removeAndClear() throws {
        let folder = try Self.makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Self.makeStore(in: folder)

        let first = Self.makeArtifact(minutesAgo: 3)
        let second = Self.makeArtifact(minutesAgo: 2)
        let third = Self.makeArtifact(minutesAgo: 1)
        for artifact in [first, second, third] {
            try store.add(artifact, replacing: nil, limits: CaptureHistoryLimits())
        }
        let foreignFile = folder.appendingPathComponent("notes.txt")
        try Data("keep me".utf8).write(to: foreignFile)

        store.remove(id: second.id)
        #expect(store.entries().map(\.id) == [third.id, first.id])
        #expect(store.loadArtifact(id: second.id) == nil)
        #expect(Self.captureFileCount(in: folder) == 4)
        #expect(Self.makeStore(in: folder).entries().map(\.id) == [third.id, first.id])

        store.removeAll()
        #expect(store.entries().isEmpty)
        #expect(Self.captureFileCount(in: folder) == 0)
        #expect(Self.makeStore(in: folder).entries().isEmpty)
        #expect(FileManager.default.fileExists(atPath: foreignFile.path))
    }

    @Test("An annotated capture replaces its original and re-adding the same id never duplicates")
    func replacingAndIdempotentAdd() throws {
        let folder = try Self.makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = Self.makeStore(in: folder)

        let other = Self.makeArtifact(minutesAgo: 9)
        let original = Self.makeArtifact(minutesAgo: 5)
        try store.add(other, replacing: nil, limits: CaptureHistoryLimits())
        try store.add(original, replacing: nil, limits: CaptureHistoryLimits())
        try store.add(original, replacing: nil, limits: CaptureHistoryLimits())
        #expect(store.entries().map(\.id) == [original.id, other.id])

        let annotated = Self.makeArtifact(minutesAgo: 1, width: 500, height: 380)
        try store.add(annotated, replacing: original.id, limits: CaptureHistoryLimits())
        #expect(store.entries().map(\.id) == [annotated.id, other.id])
        #expect(store.loadArtifact(id: original.id) == nil)
        #expect(Self.captureFileCount(in: folder) == 4)
    }

    @Test("Survives a corrupt index by rebuilding it from the capture files")
    func survivesCorruptIndex() throws {
        let folder = try Self.makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let first = Self.makeArtifact(minutesAgo: 20, width: 320, height: 200)
        let second = Self.makeArtifact(minutesAgo: 10)
        let seeding = Self.makeStore(in: folder)
        try seeding.add(first, replacing: nil, limits: CaptureHistoryLimits())
        try seeding.add(second, replacing: nil, limits: CaptureHistoryLimits())

        let indexURL = folder.appendingPathComponent("index.json")
        try Data("{ this is not json ]]".utf8).write(to: indexURL)

        let store = Self.makeStore(in: folder, now: Date())
        let recovered = store.entries()
        #expect(Set(recovered.map(\.id)) == [first.id, second.id])
        #expect(recovered.first { $0.id == first.id }?.pixelWidth == 320)
        #expect(store.loadArtifact(id: first.id)?.pixelHeight == 200)
        #expect(store.thumbnailFileURL(id: second.id) != nil)

        // The store keeps working and the index on disk is valid again.
        let third = Self.makeArtifact(minutesAgo: 0, relativeTo: Date())
        try store.add(third, replacing: nil, limits: CaptureHistoryLimits())
        #expect(store.entries().count == 3)
        #expect(Self.makeStore(in: folder, now: Date()).entries().count == 3)

        // An index that is valid JSON of the wrong shape is handled the same way,
        // and an empty folder with a broken index simply yields an empty history.
        try Data("[1, 2, 3]".utf8).write(to: indexURL)
        #expect(Self.makeStore(in: folder, now: Date()).entries().count == 3)

        let emptyFolder = try Self.makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: emptyFolder) }
        try Data("garbage".utf8).write(to: emptyFolder.appendingPathComponent("index.json"))
        #expect(Self.makeStore(in: emptyFolder).entries().isEmpty)
    }

    @Test("Purging the temporary drag buffer removes leftover drag files")
    func purgesDragBuffer() throws {
        let folder = try Self.makeTemporaryFolder()
        let leftover = folder.appendingPathComponent("Lakeshot old.png")
        try Data([0x89, 0x50]).write(to: leftover)

        MacClipboardAndExportService.purgeTemporaryDragBuffer(at: folder)
        #expect(!FileManager.default.fileExists(atPath: leftover.path))

        // Purging a folder that does not exist is a no-op.
        MacClipboardAndExportService.purgeTemporaryDragBuffer(at: folder)
        #expect(MacClipboardAndExportService.temporaryDragBufferURL.lastPathComponent == "LakeshotDragBuffer")
    }

    // MARK: - Coordinator and menu integration

    @Test("Coordinator publishes stored captures at launch and the menu stays within its height budget")
    @MainActor
    func coordinatorLoadsHistoryAndMenuShowsRecentSection() async throws {
        let folder = try Self.makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = FileCaptureHistoryStore(directoryURL: folder)
        for index in 0..<8 {
            try store.add(
                Self.makeArtifact(minutesAgo: 8 - index, relativeTo: Date()),
                replacing: nil,
                limits: CaptureHistoryLimits()
            )
        }

        let withHistory = Self.makeCoordinator(historyStore: store)
        let withoutHistory = Self.makeCoordinator(historyStore: nil)
        try await Self.waitUntil { withHistory.recentCaptures.count == 8 }
        #expect(withoutHistory.recentCaptures.isEmpty)

        let baseline = Self.fittingSize(of: MenuBarPopoverView(coordinator: withoutHistory))
        let fitting = Self.fittingSize(of: MenuBarPopoverView(coordinator: withHistory))
        #expect(Int(fitting.width) == 356)
        #expect(fitting.height > baseline.height)
        #expect(fitting.height - baseline.height < 90)
        #expect(fitting.height > 440 && fitting.height < 720, "menu height \(fitting.height), baseline \(baseline.height)")

        // Deleting and clearing go through to the store.
        withHistory.deleteRecentCapture(withHistory.recentCaptures[0])
        try await Self.waitUntil { store.entries().count == 7 }
        withHistory.clearCaptureHistory()
        try await Self.waitUntil { store.entries().isEmpty }
        #expect(withHistory.recentCaptures.isEmpty)
        #expect(Self.fittingSize(of: MenuBarPopoverView(coordinator: withHistory)).height == baseline.height)
    }

    @Test("Settings gain history fields with the documented defaults")
    func settingsDefaults() {
        let settings = LakeshotSettings()
        #expect(settings.captureHistoryEnabled)
        #expect(settings.captureHistoryLimits == CaptureHistoryLimits(maxItems: 20, maxAgeDays: 7))
        #expect(CaptureHistoryLimits(maxItems: 0, maxAgeDays: -3) == CaptureHistoryLimits(maxItems: 1, maxAgeDays: 1))
    }

    // MARK: - Helpers

    private static func makeTemporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LakeshotHistoryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func makeStore(in folder: URL, now: Date = referenceNow) -> FileCaptureHistoryStore {
        FileCaptureHistoryStore(directoryURL: folder, now: { now })
    }

    private static func makeArtifact(
        minutesAgo: Int,
        mode: CaptureMode = .area,
        width: Int = 480,
        height: Int = 300,
        relativeTo reference: Date = referenceNow
    ) -> CapturedArtifact {
        CapturedArtifact(
            image: makeSolidImage(width: width, height: height),
            mode: mode,
            capturedAt: reference.addingTimeInterval(TimeInterval(-minutesAgo * 60))
        )
    }

    private static func makeSolidImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    /// Number of `<uuid>.png` and `<uuid>.thumb.png` files (everything except the index).
    private static func captureFileCount(in folder: URL) -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".png") }.count
    }

    @MainActor
    private static func makeCoordinator(historyStore: CaptureHistoryStoreProtocol?) -> LakeshotCoordinator {
        let engine = HistoryDummyEngine(image: makeSolidImage(width: 400, height: 300))
        let exportService = MacClipboardAndExportService(
            pasteboardName: NSPasteboard.Name("com.mainlake.lakeshot.test.history.\(UUID().uuidString)")
        )
        let repository = HistoryStaticSettingsRepo()
        return LakeshotCoordinator(
            captureUseCase: CaptureScreenUseCase(
                captureEngine: engine,
                exportService: exportService,
                settingsRepository: repository
            ),
            captureEngine: engine,
            recordingEngine: HistoryDummyRecorder(),
            exportService: exportService,
            permissionService: HistoryDummyPermissionService(),
            settingsRepository: repository,
            historyStore: historyStore
        )
    }

    @MainActor
    private static func fittingSize(of view: MenuBarPopoverView) -> CGSize {
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = [.preferredContentSize]
        hosting.view.layoutSubtreeIfNeeded()
        return hosting.view.fittingSize
    }

    @MainActor
    private static func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for the capture history to settle")
    }
}

private final class HistoryDummyEngine: ScreenCaptureEngineProtocol, @unchecked Sendable {
    let image: CGImage
    init(image: CGImage) { self.image = image }
    func prepareFrozenDisplaySnapshot() async throws -> FrozenDisplaySnapshot {
        FrozenDisplaySnapshot(displayID: 1, image: image, displayFrame: .zero, scaleFactor: 2, visibleWindows: [])
    }
    func fetchOpenWindowsWithThumbnails() async throws -> [WindowDescriptor] { [] }
    func captureActiveDisplay() async throws -> CapturedArtifact { CapturedArtifact(image: image, mode: .activeDisplay) }
    func captureWindow(windowID: UInt32, includeShadow: Bool) async throws -> CapturedArtifact {
        CapturedArtifact(image: image, mode: .singleWindow)
    }
    func captureMultipleWindows(
        windowIDs: [UInt32],
        layout: MultiWindowLayoutStyle,
        includeShadow: Bool
    ) async throws -> CapturedArtifact {
        CapturedArtifact(image: image, mode: .multiWindow)
    }
    func listCapturableApplications() async throws -> [CapturableApplication] { [] }
}

private final class HistoryStaticSettingsRepo: SettingsRepositoryProtocol, Sendable {
    func loadSettings() -> LakeshotSettings { LakeshotSettings() }
    func saveSettings(_ settings: LakeshotSettings) {}
}

private final class HistoryDummyRecorder: ScreenRecordingEngineProtocol, Sendable {
    var isRecording: Bool { false }
    func availableMicrophones() async -> [AudioInputDevice] { [] }
    func startRecording(
        target: RecordingTarget,
        configuration: RecordingConfiguration,
        outputDirectoryURL: URL
    ) async throws {}
    func stopRecording() async throws -> [URL] { [] }
}

private final class HistoryDummyPermissionService: PermissionServiceProtocol, Sendable {
    func currentStatus() async -> PermissionStatus {
        PermissionStatus(screenCaptureGranted: true, microphoneGranted: true, accessibilityGranted: true)
    }
    func requestScreenCaptureAccess() async -> Bool { true }
    func requestMicrophoneAccess() async -> Bool { true }
    func requestAccessibilityAccessIfNeeded() -> Bool { true }
}
