import Foundation

/// Lightweight metadata describing one capture kept in the recent-captures history.
/// The pixels live on disk; only this small record is held in memory while the app idles.
public struct CaptureHistoryEntry: Identifiable, Sendable, Equatable, Codable {
    public let id: UUID
    public let capturedAt: Date
    public let mode: CaptureMode
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let scaleFactor: Double
    public let suggestedFilename: String

    public init(
        id: UUID,
        capturedAt: Date,
        mode: CaptureMode,
        pixelWidth: Int,
        pixelHeight: Int,
        scaleFactor: Double,
        suggestedFilename: String
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.mode = mode
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.scaleFactor = scaleFactor
        self.suggestedFilename = suggestedFilename
    }
}

/// Retention policy applied whenever the history is pruned.
public struct CaptureHistoryLimits: Sendable, Equatable {
    public static let defaultMaxItems = 20
    public static let defaultMaxAgeDays = 7

    public var maxItems: Int
    public var maxAgeDays: Int

    public init(
        maxItems: Int = CaptureHistoryLimits.defaultMaxItems,
        maxAgeDays: Int = CaptureHistoryLimits.defaultMaxAgeDays
    ) {
        self.maxItems = max(1, maxItems)
        self.maxAgeDays = max(1, maxAgeDays)
    }

    public var maxAgeSeconds: TimeInterval {
        TimeInterval(maxAgeDays) * 86_400
    }
}

/// Driven port for the on-disk history of recent captures.
/// Implementations must be safe to call from any thread; calls may block on file I/O,
/// so presentation code is expected to invoke them off the main actor.
public protocol CaptureHistoryStoreProtocol: Sendable {
    /// All retained entries, newest first.
    func entries() -> [CaptureHistoryEntry]

    /// Persists `artifact` and prunes to `limits`. When `replacing` names an existing entry
    /// (for example the original of an annotated capture), that entry is removed in the same step.
    /// Adding an artifact whose id is already stored overwrites it instead of duplicating it.
    @discardableResult
    func add(
        _ artifact: CapturedArtifact,
        replacing replacedID: UUID?,
        limits: CaptureHistoryLimits
    ) throws -> CaptureHistoryEntry

    /// Loads the full-resolution capture back from disk, or `nil` if it is gone or unreadable.
    func loadArtifact(id: UUID) -> CapturedArtifact?

    /// Location of the small thumbnail for an entry, or `nil` if it is not on disk.
    func thumbnailFileURL(id: UUID) -> URL?

    func remove(id: UUID)
    func removeAll()

    /// Drops entries beyond the count or age limits, plus any files no entry refers to.
    func prune(limits: CaptureHistoryLimits)
}
