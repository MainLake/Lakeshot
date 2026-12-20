import CoreGraphics
import Foundation

/// Non-destructive vector and privacy tools available in Annotation Studio.
public enum AnnotationTool: String, Sendable, CaseIterable, Codable {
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

    public var displayName: String {
        switch self {
        case .arrow: return "Arrow"
        case .rectangle: return "Rectangle"
        case .ellipse: return "Circle"
        case .highlighter: return "Highlight"
        case .stepCounter: return "Steps"
        case .text: return "Text"
        case .emoji: return "Emoji"
        case .blur: return "Blur"
        case .pixelate: return "Pixelate"
        case .smartErase: return "Erase"
        case .crop: return "Crop"
        }
    }

    public var systemSymbolName: String {
        switch self {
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
    public static let lakeBlue = RGBAColor(red: 0.16, green: 0.56, blue: 1.0)
    public static let emerald = RGBAColor(red: 0.18, green: 0.82, blue: 0.48)
    public static let amber = RGBAColor(red: 1.0, green: 0.74, blue: 0.12)
    public static let pureWhite = RGBAColor(red: 1.0, green: 1.0, blue: 1.0)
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
        CGRect(
            x: min(startPoint.x, endPoint.x),
            y: min(startPoint.y, endPoint.y),
            width: abs(endPoint.x - startPoint.x),
            height: abs(endPoint.y - startPoint.y)
        )
    }
}
