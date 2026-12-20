import AppKit
import CoreDomain
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Metal

/// GPU-assisted non-destructive vector & privacy filter renderer with immediate cache reclamation.
public struct AnnotationRenderer: Sendable {
    public init() {}

    /// Renders all annotation items onto the full-resolution Retina CGImage.
    /// Item coordinates are expressed in normalized [0.0 ... 1.0] top-left image space for resolution independence.
    public func render(baseImage: CGImage, items: [AnnotationItem]) -> CGImage {
        guard !items.isEmpty else { return baseImage }

        let width = baseImage.width
        let height = baseImage.height
        let fullBounds = CGRect(x: 0, y: 0, width: width, height: height)

        // Create Metal-backed CoreImage context for instant <0.3ms blur & pixelate shaders
        let metalDevice = MTLCreateSystemDefaultDevice()
        let ciContext: CIContext = if let metalDevice {
            CIContext(mtlDevice: metalDevice, options: [.cacheIntermediates: false])
        } else {
            CIContext(options: [.cacheIntermediates: false])
        }
        defer {
            ciContext.clearCaches()
        }

        var workingImage = baseImage

        // Pass 1: Apply GPU privacy filters (Blur, Pixelate) directly on working image regions
        let filterItems = items.filter { $0.tool == .blur || $0.tool == .pixelate }
        if !filterItems.isEmpty {
            var ciBase = CIImage(cgImage: workingImage)
            for item in filterItems {
                let rect = denormalizeRect(item.boundingRect, width: CGFloat(width), height: CGFloat(height), flipY: true)
                    .intersection(fullBounds)
                guard rect.width > 2, rect.height > 2 else { continue }

                let filteredFull: CIImage
                if item.tool == .blur {
                    let blur = CIFilter.gaussianBlur()
                    blur.inputImage = ciBase.clampedToExtent()
                    blur.radius = Float(max(14.0, CGFloat(width) * 0.012))
                    filteredFull = (blur.outputImage ?? ciBase).cropped(to: fullBounds)
                } else {
                    let pixellate = CIFilter.pixellate()
                    pixellate.inputImage = ciBase.clampedToExtent()
                    pixellate.scale = Float(max(16.0, CGFloat(width) * 0.014))
                    filteredFull = (pixellate.outputImage ?? ciBase).cropped(to: fullBounds)
                }

                let croppedPatch = filteredFull.cropped(to: rect)
                ciBase = croppedPatch.composited(over: ciBase)
            }
            if let rendered = ciContext.createCGImage(ciBase, from: fullBounds) {
                workingImage = rendered
            }
        }

        // Pass 2: Draw crisp vector shapes, smart erase patches, numbered badges, text, and emojis
        let colorSpace = workingImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return workingImage
        }

        ctx.interpolationQuality = .high
        ctx.draw(workingImage, in: fullBounds)

        let scale = max(1.0, CGFloat(width) / 1440.0)

        for item in items where item.tool != .blur && item.tool != .pixelate && item.tool != .crop {
            let p1 = denormalizePoint(item.startPoint, width: CGFloat(width), height: CGFloat(height), flipY: true)
            let p2 = denormalizePoint(item.endPoint, width: CGFloat(width), height: CGFloat(height), flipY: true)
            let rect = CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            )
            let strokeColor = CGColor(
                red: item.color.red,
                green: item.color.green,
                blue: item.color.blue,
                alpha: item.color.alpha
            )
            let scaledWidth = item.strokeWidth * 2.0 * scale

            ctx.saveGState()
            switch item.tool {
            case .smartErase:
                let sampleColor = sampleBorderColor(in: workingImage, around: rect)
                ctx.setFillColor(sampleColor)
                let path = CGPath(roundedRect: rect, cornerWidth: 4 * scale, cornerHeight: 4 * scale, transform: nil)
                ctx.addPath(path)
                ctx.fillPath()

            case .rectangle:
                ctx.setStrokeColor(strokeColor)
                ctx.setLineWidth(scaledWidth)
                let path = CGPath(roundedRect: rect, cornerWidth: 8 * scale, cornerHeight: 8 * scale, transform: nil)
                ctx.addPath(path)
                ctx.strokePath()

            case .ellipse:
                ctx.setStrokeColor(strokeColor)
                ctx.setLineWidth(scaledWidth)
                ctx.strokeEllipse(in: rect)

            case .highlighter:
                ctx.setStrokeColor(
                    CGColor(red: item.color.red, green: item.color.green, blue: item.color.blue, alpha: 0.36)
                )
                ctx.setLineWidth(max(18.0 * scale, scaledWidth * 4.2))
                ctx.setLineCap(.round)
                ctx.move(to: p1)
                ctx.addLine(to: p2)
                ctx.strokePath()

            case .arrow:
                drawArrow(in: ctx, from: p1, to: p2, color: strokeColor, lineWidth: scaledWidth)

            case .stepCounter:
                let radius = 18.0 * scale
                let badgeRect = CGRect(x: p1.x - radius, y: p1.y - radius, width: radius * 2, height: radius * 2)
                ctx.setFillColor(strokeColor)
                ctx.fillEllipse(in: badgeRect)
                ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
                ctx.setLineWidth(2.0 * scale)
                ctx.strokeEllipse(in: badgeRect)
                let label = "\(item.stepIndex ?? 1)"
                drawCenteredText(label, in: ctx, center: p1, fontSize: 18 * scale, color: .white, bold: true)

            case .text, .emoji:
                let text = item.textPayload ?? (item.tool == .emoji ? "🔥" : "Note")
                let fontSize = (item.tool == .emoji ? 38.0 : 24.0) * scale
                let nsColor = NSColor(
                    calibratedRed: item.color.red,
                    green: item.color.green,
                    blue: item.color.blue,
                    alpha: item.color.alpha
                )
                drawCenteredText(text, in: ctx, center: p1, fontSize: fontSize, color: nsColor, bold: true)

            default:
                break
            }
            ctx.restoreGState()
        }

        var composited = ctx.makeImage() ?? workingImage

        // Pass 3: Optional non-destructive Crop tool item (uses last crop item if present)
        if let cropItem = items.last(where: { $0.tool == .crop }) {
            let cropRect = denormalizeRect(
                cropItem.boundingRect,
                width: CGFloat(width),
                height: CGFloat(height),
                flipY: false
            ).intersection(fullBounds)
            if cropRect.width > 12, cropRect.height > 12,
               let cropped = composited.cropping(to: cropRect) {
                composited = cropped
            }
        }

        return composited
    }

    private func denormalizePoint(_ pt: CGPoint, width: CGFloat, height: CGFloat, flipY: Bool) -> CGPoint {
        CGPoint(
            x: pt.x * width,
            y: flipY ? (1.0 - pt.y) * height : pt.y * height
        )
    }

    private func denormalizeRect(_ rect: CGRect, width: CGFloat, height: CGFloat, flipY: Bool) -> CGRect {
        let x = rect.origin.x * width
        let w = rect.size.width * width
        let h = rect.size.height * height
        let y = flipY ? (1.0 - (rect.origin.y + rect.size.height)) * height : rect.origin.y * height
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func drawArrow(in ctx: CGContext, from start: CGPoint, to end: CGPoint, color: CGColor, lineWidth: CGFloat) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 4 else { return }

        let angle = atan2(dy, dx)
        let headLength = max(lineWidth * 3.8, 16.0)
        let headAngle: CGFloat = .pi / 6.2

        let shaftEnd = CGPoint(
            x: end.x - headLength * 0.72 * cos(angle),
            y: end.y - headLength * 0.72 * sin(angle)
        )

        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.move(to: start)
        ctx.addLine(to: shaftEnd)
        ctx.strokePath()

        let wing1 = CGPoint(
            x: end.x - headLength * cos(angle - headAngle),
            y: end.y - headLength * sin(angle - headAngle)
        )
        let wing2 = CGPoint(
            x: end.x - headLength * cos(angle + headAngle),
            y: end.y - headLength * sin(angle + headAngle)
        )

        ctx.setFillColor(color)
        ctx.move(to: end)
        ctx.addLine(to: wing1)
        ctx.addLine(to: wing2)
        ctx.closePath()
        ctx.fillPath()
    }

    private func drawCenteredText(
        _ string: String,
        in ctx: CGContext,
        center: CGPoint,
        fontSize: CGFloat,
        color: NSColor,
        bold: Bool
    ) {
        let font = bold ? NSFont.boldSystemFont(ofSize: fontSize) : NSFont.systemFont(ofSize: fontSize)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        let attrString = NSAttributedString(string: string, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrString)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        ctx.textPosition = CGPoint(
            x: center.x - bounds.width / 2.0,
            y: center.y - bounds.height / 3.0
        )
        CTLineDraw(line, ctx)
    }

    private func sampleBorderColor(in image: CGImage, around rect: CGRect) -> CGColor {
        let sampleX = max(0, min(image.width - 1, Int(rect.minX) - 2))
        let sampleY = max(0, min(image.height - 1, image.height - Int(rect.maxY) - 2))
        let onePixelRect = CGRect(x: sampleX, y: sampleY, width: 1, height: 1)
        guard let pixelCrop = image.cropping(to: onePixelRect) else {
            return CGColor(red: 0.95, green: 0.95, blue: 0.96, alpha: 1.0)
        }
        var rgba = [UInt8](repeating: 245, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        if let pixelCtx = CGContext(
            data: &rgba,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            pixelCtx.draw(pixelCrop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return CGColor(
            red: CGFloat(rgba[0]) / 255.0,
            green: CGFloat(rgba[1]) / 255.0,
            blue: CGFloat(rgba[2]) / 255.0,
            alpha: 1.0
        )
    }
}
