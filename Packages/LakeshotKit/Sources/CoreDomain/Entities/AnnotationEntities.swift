import CoreGraphics
import Foundation

/// Non-destructive vector and privacy tools available in Annotation Studio.
public enum AnnotationTool: String, Sendable, CaseIterable, Codable {
    case selectMove
    case arrow
    case rectangle
    case ellipse
    case highlighter
    case stepCounter
    case text
    case emoji
    case blur
    case pixelate
    case smartErase
    case crop
    /// Opaque solid box. Unlike blur/pixelate nothing of the covered pixels survives; used by Auto-Redact.
    case redact

    /// Tools offered in the Annotation Studio tool strip (`redact` is only created by Auto-Redact).
    public static var toolbarCases: [AnnotationTool] {
        allCases.filter { $0 != .redact }
    }

    public var displayName: String {
        switch self {
        case .selectMove: return "Move"
        case .arrow: return "Arrow"
        case .rectangle: return "Box"
        case .ellipse: return "Circle"
        case .highlighter: return "Marker"
        case .stepCounter: return "Steps"
        case .text: return "Text"
        case .emoji: return "Emoji"
        case .blur: return "Blur"
        case .pixelate: return "Pixel"
        case .smartErase: return "Erase"
        case .crop: return "Crop"
        case .redact: return "Redact"
        }
    }

    public var helpDescription: String {
        switch self {
        case .selectMove: return "Select, drag to reposition, or press Delete to remove an item"
        case .arrow: return "Draw directional pointer arrow"
        case .rectangle: return "Draw rounded highlight box"
        case .ellipse: return "Draw circle or oval callout"
        case .highlighter: return "Draw translucent marker highlight"
        case .stepCounter: return "Click to place numbered step badges (1, 2, 3...)"
        case .text: return "Click to place custom text callout"
        case .emoji: return "Click to stamp selected emoji"
        case .blur: return "Drag over sensitive data to apply smooth Gaussian blur"
        case .pixelate: return "Drag over sensitive data to pixelate"
        case .smartErase: return "Cover unwanted UI elements using surrounding background color"
        case .crop: return "Drag to crop image canvas"
        case .redact: return "Cover sensitive data with an opaque box"
        }
    }

    public var systemSymbolName: String {
        switch self {
        case .selectMove: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .highlighter: return "highlighter"
        case .stepCounter: return "1.circle.fill"
        case .text: return "textformat"
        case .emoji: return "face.smiling"
        case .blur: return "drop.halffull"
        case .pixelate: return "squareshape.split.3x3"
        case .smartErase: return "eraser.fill"
        case .crop: return "crop"
        case .redact: return "eye.slash.fill"
        }
    }
}

/// Optional studio backdrop frame style for presentation-ready screenshots.
public enum CanvasBackdropStyle: String, Sendable, CaseIterable, Codable {
    case none
    case oceanGradient
    case midnightSlate
    case sunsetWarm

    public var displayName: String {
        switch self {
        case .none: return "No Backdrop"
        case .oceanGradient: return "Lake Blue"
        case .midnightSlate: return "Dark Studio"
        case .sunsetWarm: return "Warm Sunset"
        }
    }
}

/// RGBA color value decoupled from SwiftUI/AppKit color classes.
public struct RGBAColor: Sendable, Equatable, Codable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let coralRed = RGBAColor(red: 1.0, green: 0.27, blue: 0.23)
    public static let lakeBlue = RGBAColor(red: 0.14, green: 0.54, blue: 1.0)
    public static let emerald = RGBAColor(red: 0.14, green: 0.78, blue: 0.45)
    public static let amber = RGBAColor(red: 0.98, green: 0.70, blue: 0.08)
    public static let pureWhite = RGBAColor(red: 1.0, green: 1.0, blue: 1.0)
    public static let inkBlack = RGBAColor(red: 0.10, green: 0.11, blue: 0.13)
}

/// Single vector or filter element inside an annotation session.
public struct AnnotationItem: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var tool: AnnotationTool
    public var startPoint: CGPoint
    public var endPoint: CGPoint
    public var color: RGBAColor
    public var strokeWidth: CGFloat
    public var textPayload: String?
    public var stepIndex: Int?

    public init(
        id: UUID = UUID(),
        tool: AnnotationTool,
        startPoint: CGPoint,
        endPoint: CGPoint,
        color: RGBAColor = .coralRed,
        strokeWidth: CGFloat = 3.5,
        textPayload: String? = nil,
        stepIndex: Int? = nil
    ) {
        self.id = id
        self.tool = tool
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.color = color
        self.strokeWidth = strokeWidth
        self.textPayload = textPayload
        self.stepIndex = stepIndex
    }

    public var boundingRect: CGRect {
        if tool == .stepCounter || tool == .text || tool == .emoji {
            let pad: CGFloat = 0.035
            return CGRect(
                x: startPoint.x - pad,
                y: startPoint.y - pad,
                width: pad * 2,
                height: pad * 2
            )
        }
        return CGRect(
            x: min(startPoint.x, endPoint.x),
            y: min(startPoint.y, endPoint.y),
            width: max(0.015, abs(endPoint.x - startPoint.x)),
            height: max(0.015, abs(endPoint.y - startPoint.y))
        )
    }

    /// Moves the item, stopping at the image edges without changing its size.
    public mutating func translate(dx: CGFloat, dy: CGFloat) {
        let box = boundingRect
        let dx = max(min(0, -box.minX), min(dx, max(0, 1 - box.maxX)))
        let dy = max(min(0, -box.minY), min(dy, max(0, 1 - box.maxY)))
        startPoint = CGPoint(x: startPoint.x + dx, y: startPoint.y + dy)
        endPoint = CGPoint(x: endPoint.x + dx, y: endPoint.y + dy)
    }
}
