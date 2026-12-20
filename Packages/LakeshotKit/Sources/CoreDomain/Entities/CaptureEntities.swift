import CoreGraphics
import Foundation

/// Supported screenshot and workspace capture modes.
public enum CaptureMode: String, Sendable, CaseIterable, Codable {
    case area
    case singleWindow
    case multiWindow
    case activeDisplay
    case allDisplays
    /// Tall image stitched from a region while the user scrolls its content.
    case scrolling
}

/// Multi-window arrangement style for both screenshots and multi-window video recordings.
public enum MultiWindowLayoutStyle: String, Sendable, CaseIterable, Codable {
    case sideBySide
    case topAndBottom
    case originalScreenPositions

    public var displayName: String {
        switch self {
        case .sideBySide: return "Side by Side (Horizontal Studio)"
        case .topAndBottom: return "Stacked (Top & Bottom)"
        case .originalScreenPositions: return "Screen Positions"
        }
    }

    public var systemSymbolName: String {
        switch self {
        case .sideBySide: return "rectangle.split.2x1.fill"
        case .topAndBottom: return "rectangle.split.1x2.fill"
        case .originalScreenPositions: return "macwindow.on.rectangle"
        }
    }
}

/// Corner placement for the floating Quick Access preview card.
public enum PreviewCornerPosition: String, Sendable, CaseIterable, Codable {
    case bottomRight
    case bottomLeft
    case topRight
    case topLeft

    public var displayName: String {
        switch self {
        case .bottomRight: return "Bottom Right (macOS Standard)"
        case .bottomLeft: return "Bottom Left"
        case .topRight: return "Top Right"
        case .topLeft: return "Top Left"
        }
    }
}

/// Geometry and live preview representation of an open macOS window (including occluded windows).
public struct WindowDescriptor: Identifiable, Sendable, Equatable {
    public let id: UInt32
    public let title: String
    public let ownerName: String
    public let bundleIdentifier: String?
    public let frame: CGRect
    public let layer: Int
    public let thumbnail: CGImage?

    public init(
        id: UInt32,
        title: String,
        ownerName: String,
        bundleIdentifier: String?,
        frame: CGRect,
        layer: Int,
        thumbnail: CGImage? = nil
    ) {
        self.id = id
        self.title = title
        self.ownerName = ownerName
        self.bundleIdentifier = bundleIdentifier
        self.frame = frame
        self.layer = layer
        self.thumbnail = thumbnail
    }

    public static func == (lhs: WindowDescriptor, rhs: WindowDescriptor) -> Bool {
        lhs.id == rhs.id &&
        lhs.title == rhs.title &&
        lhs.ownerName == rhs.ownerName &&
        lhs.frame == rhs.frame
    }
}

/// Represents a captured still frame backed by unified GPU/CoreGraphics image memory.
public struct CapturedArtifact: Identifiable, Sendable {
    public let id: UUID
    public let image: CGImage
    public let mode: CaptureMode
    public let capturedAt: Date
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let scaleFactor: CGFloat
    public let suggestedFilename: String

    public init(
        id: UUID = UUID(),
        image: CGImage,
        mode: CaptureMode,
        capturedAt: Date = Date(),
        scaleFactor: CGFloat = 2.0,
        suggestedFilename: String? = nil
    ) {
        self.id = id
        self.image = image
        self.mode = mode
        self.capturedAt = capturedAt
        self.pixelWidth = image.width
        self.pixelHeight = image.height
        self.scaleFactor = scaleFactor
        if let suggestedFilename {
            self.suggestedFilename = suggestedFilename
        } else {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            self.suggestedFilename = "Lakeshot \(formatter.string(from: capturedAt))"
        }
    }
}

/// Represents a detected text region inside an image with top-left normalized [0...1] coordinates.
public struct OCRTextBlock: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let text: String
    public let normalizedRect: CGRect
    public let confidence: Float

    public init(
        id: UUID = UUID(),
        text: String,
        normalizedRect: CGRect,
        confidence: Float = 1.0
    ) {
        self.id = id
        self.text = text
        self.normalizedRect = normalizedRect
        self.confidence = confidence
    }
}

/// Supported still image output formats.
public enum ImageExportFormat: String, Sendable, CaseIterable, Codable {
    case png
    case jpeg
    case heic

    public var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        }
    }

    public var displayName: String {
        switch self {
        case .png: return "PNG (Lossless)"
        case .jpeg: return "JPEG (Compact)"
        case .heic: return "HEIC (Apple Silicon High Efficiency)"
        }
    }
}
