import CoreDomain
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// File-backed history of recent captures.
///
/// Layout inside the history folder (default `~/Library/Application Support/Lakeshot/History/`):
/// - `<uuid>.png`        full-resolution capture
/// - `<uuid>.thumb.png`  small thumbnail for the menu strip
/// - `index.json`        entry metadata, newest first
///
/// Only the metadata is cached in memory. If `index.json` is missing or unreadable the index is
/// rebuilt from the PNG files that are present, so a corrupt index never loses captures.
public final class FileCaptureHistoryStore: CaptureHistoryStoreProtocol, @unchecked Sendable {
    public static let thumbnailMaxPixelSize = 240

    private struct IndexFile: Codable {
        var version: Int
        var entries: [CaptureHistoryEntry]
    }

    private let directoryURL: URL
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var cachedEntries: [CaptureHistoryEntry]?

    /// Default location: `~/Library/Application Support/Lakeshot/History/`.
    public static var defaultDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Lakeshot", isDirectory: true)
            .appendingPathComponent("History", isDirectory: true)
    }

    public init(
        directoryURL: URL = FileCaptureHistoryStore.defaultDirectoryURL,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directoryURL = directoryURL
        self.now = now
    }

    // MARK: - CaptureHistoryStoreProtocol

    public func entries() -> [CaptureHistoryEntry] {
        lock.withLock { loadedEntries() }
    }

    @discardableResult
    public func add(
        _ artifact: CapturedArtifact,
        replacing replacedID: UUID?,
        limits: CaptureHistoryLimits
    ) throws -> CaptureHistoryEntry {
        // Encode outside the lock: a Retina full-screen PNG takes a noticeable moment.
        let pngData = try Self.encodePNG(artifact.image)
        let thumbnailData = Self.makeThumbnailPNG(fromEncodedImage: pngData)

        let entry = CaptureHistoryEntry(
            id: artifact.id,
            capturedAt: artifact.capturedAt,
            mode: artifact.mode,
            pixelWidth: artifact.pixelWidth,
            pixelHeight: artifact.pixelHeight,
            scaleFactor: Double(artifact.scaleFactor),
            suggestedFilename: artifact.suggestedFilename
        )

        try lock.withLock {
            do {
                try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
                try pngData.write(to: imageURL(for: entry.id), options: .atomic)
            } catch {
                throw LakeshotError.exportFailed(reason: "Could not write capture history: \(error.localizedDescription)")
            }
            if let thumbnailData {
                try? thumbnailData.write(to: thumbnailURL(for: entry.id), options: .atomic)
            }

            var list = loadedEntries()
            if let replacedID, replacedID != entry.id {
                list.removeAll { $0.id == replacedID }
                deleteFiles(for: replacedID)
            }
            list.removeAll { $0.id == entry.id }
            list.insert(entry, at: 0)
            store(pruned(list, limits: limits))
        }
        return entry
    }

    public func loadArtifact(id: UUID) -> CapturedArtifact? {
        guard let entry = entries().first(where: { $0.id == id }),
              let source = CGImageSourceCreateWithURL(imageURL(for: id) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return CapturedArtifact(
            id: entry.id,
            image: image,
            mode: entry.mode,
            capturedAt: entry.capturedAt,
            scaleFactor: CGFloat(entry.scaleFactor),
            suggestedFilename: entry.suggestedFilename
        )
    }

    public func thumbnailFileURL(id: UUID) -> URL? {
        let url = thumbnailURL(for: id)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func remove(id: UUID) {
        lock.withLock {
            var list = loadedEntries()
            list.removeAll { $0.id == id }
            deleteFiles(for: id)
            store(list)
        }
    }

    public func removeAll() {
        lock.withLock {
            let fm = FileManager.default
            let contents = (try? fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)) ?? []
            // Only delete what this store owns, never unrelated files someone dropped in the folder.
            for url in contents where Self.captureID(fromFileName: url.lastPathComponent) != nil {
                try? fm.removeItem(at: url)
            }
            try? fm.removeItem(at: indexURL)
            cachedEntries = []
        }
    }

    public func prune(limits: CaptureHistoryLimits) {
        lock.withLock {
            store(pruned(loadedEntries(), limits: limits))
        }
    }

    // MARK: - Index (call with lock held)

    private var indexURL: URL {
        directoryURL.appendingPathComponent("index.json")
    }

    private func imageURL(for id: UUID) -> URL {
        directoryURL.appendingPathComponent("\(id.uuidString).png")
    }

    private func thumbnailURL(for id: UUID) -> URL {
        directoryURL.appendingPathComponent("\(id.uuidString).thumb.png")
    }

    private func loadedEntries() -> [CaptureHistoryEntry] {
        if let cachedEntries { return cachedEntries }

        let fm = FileManager.default
        var list: [CaptureHistoryEntry]
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? Self.makeDecoder().decode(IndexFile.self, from: data) {
            // Drop entries whose image has vanished from disk.
            list = decoded.entries.filter { fm.fileExists(atPath: imageURL(for: $0.id).path) }
        } else {
            list = rebuildEntriesFromFiles()
            if !list.isEmpty || fm.fileExists(atPath: indexURL.path) {
                writeIndex(list)
            }
        }
        list = Self.sortedNewestFirst(list)
        cachedEntries = list
        return list
    }

    /// Recovery path for a missing or corrupt index: every `<uuid>.png` becomes an entry again.
    private func rebuildEntriesFromFiles() -> [CaptureHistoryEntry] {
        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []

        return contents.compactMap { url -> CaptureHistoryEntry? in
            let name = url.lastPathComponent
            guard !name.hasSuffix(".thumb.png"),
                  let id = Self.captureID(fromFileName: name),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int else {
                return nil
            }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let capturedAt = modified ?? now()
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            return CaptureHistoryEntry(
                id: id,
                capturedAt: capturedAt,
                mode: .area,
                pixelWidth: width,
                pixelHeight: height,
                scaleFactor: 2.0,
                suggestedFilename: "Lakeshot \(formatter.string(from: capturedAt))"
            )
        }
    }

    private func pruned(_ list: [CaptureHistoryEntry], limits: CaptureHistoryLimits) -> [CaptureHistoryEntry] {
        let cutoff = now().addingTimeInterval(-limits.maxAgeSeconds)
        let fresh = Self.sortedNewestFirst(list).filter { $0.capturedAt >= cutoff }
        let kept = Array(fresh.prefix(limits.maxItems))

        let keptIDs = Set(kept.map(\.id))
        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)) ?? []
        // Removes pruned captures and any orphaned image or thumbnail left by an interrupted write.
        for url in contents {
            if let id = Self.captureID(fromFileName: url.lastPathComponent), !keptIDs.contains(id) {
                try? fm.removeItem(at: url)
            }
        }
        return kept
    }

    private func store(_ list: [CaptureHistoryEntry]) {
        cachedEntries = list
        writeIndex(list)
    }

    private func writeIndex(_ list: [CaptureHistoryEntry]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(IndexFile(version: 1, entries: list)) else { return }
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try? data.write(to: indexURL, options: .atomic)
    }

    private func deleteFiles(for id: UUID) {
        try? FileManager.default.removeItem(at: imageURL(for: id))
        try? FileManager.default.removeItem(at: thumbnailURL(for: id))
    }

    // MARK: - Helpers

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func sortedNewestFirst(_ list: [CaptureHistoryEntry]) -> [CaptureHistoryEntry] {
        // Stable for equal timestamps so the most recently inserted entry stays in front.
        list.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.capturedAt != rhs.element.capturedAt {
                    return lhs.element.capturedAt > rhs.element.capturedAt
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// Returns the capture id for `<uuid>.png` and `<uuid>.thumb.png`, `nil` for any other file.
    private static func captureID(fromFileName name: String) -> UUID? {
        let stem: Substring
        if name.hasSuffix(".thumb.png") {
            stem = name.dropLast(".thumb.png".count)
        } else if name.hasSuffix(".png") {
            stem = name.dropLast(".png".count)
        } else {
            return nil
        }
        return UUID(uuidString: String(stem))
    }

    private static func encodePNG(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw LakeshotError.exportFailed(reason: "Failed to initialize PNG encoder for capture history.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw LakeshotError.exportFailed(reason: "Failed to encode capture for history.")
        }
        return data as Data
    }

    private static func makeThumbnailPNG(fromEncodedImage data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailMaxPixelSize
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return try? encodePNG(thumbnail)
    }
}
