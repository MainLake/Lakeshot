import CoreGraphics
import Foundation

///Supported screenshot and workspace capture modes.
public enum CaptureMode: String, Sendable, CaseIterable, Codable {
    case area
    case singleWindow
    case multiWindow
    case activeDisplay
    case allDisplays
}

/// Geometry representation decoupled from AppKit/SwiftUI views.
public struct WindowDescriptor: Identifiable, Sendable, Equatable {
    public let id: UInt32
    public let title: String
    public let ownerName: String
    public let bundleIdentifier: String?
    public let frame: CGRect
    public let layer: Int

    public init(
        id: UInt32,
        title: String,
        ownerName: String,
        bundleIdentifier: String?,
        frame: CGRect,
        layer: Int
    ) {
        self.id = id
        self.title = title
        self.ownerName = ownerName
        self.bundleIdentifier = bundleIdentifier
        self.frame = frame
        self.layer = layer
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
