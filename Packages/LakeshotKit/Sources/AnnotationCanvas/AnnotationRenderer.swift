import AppKit
import CoreDomain
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Metal

/// Relates points on the rendered output (what the editor shows, after crop and backdrop) to points on
/// the untouched source image, where every `AnnotationItem` stores its coordinates.
/// All values are normalized 0...1 with a top-left origin.
public struct AnnotationCanvasMapping: Sendable, Equatable {
    /// Part of the source image that survives the crop.
    public let sourceRect: CGRect
    /// Where that part sits inside the rendered output (inset by the backdrop padding, if any).
    public let contentRect: CGRect

    public init(sourceRect: CGRect, contentRect: CGRect) {
        self.sourceRect = sourceRect
        self.contentRect = contentRect
    }

    public static let identity = AnnotationCanvasMapping(
        sourceRect: CGRect(x: 0, y: 0, width: 1, height: 1),
        contentRect: CGRect(x: 0, y: 0, width: 1, height: 1)
    )

    /// Output point → source point. Points on the backdrop margin snap to the nearest image edge.
    public func toSource(_ point: CGPoint) -> CGPoint {
        let qx = min(1, max(0, (point.x - contentRect.minX) / max(contentRect.width, .leastNonzeroMagnitude)))
        let qy = min(1, max(0, (point.y - contentRect.minY) / max(contentRect.height, .leastNonzeroMagnitude)))
        return CGPoint(
            x: sourceRect.minX + qx * sourceRect.width,
            y: sourceRect.minY + qy * sourceRect.height
        )
    }

    /// Source point → output point (may fall outside 0...1 for items that were cropped away).
    public func toOutput(_ point: CGPoint) -> CGPoint {
        let qx = (point.x - sourceRect.minX) / max(sourceRect.width, .leastNonzeroMagnitude)
        let qy = (point.y - sourceRect.minY) / max(sourceRect.height, .leastNonzeroMagnitude)
        return CGPoint(
            x: contentRect.minX + qx * contentRect.width,
            y: contentRect.minY + qy * contentRect.height
        )
    }
}

/// GPU-assisted non-destructive vector, privacy filter, and Studio Backdrop renderer.
public struct AnnotationRenderer: Sendable {
    public init() {}

    // Lazy, shared and thread-safe. The Metal-backed context retains its device.
    private static let ciContext: CIContext = {
        let options: [CIContextOption: Any] = [.cacheIntermediates: false]
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: options)
        }
        return CIContext(options: options)
    }()

    // Keep the crop mapping and existing redactions stable until the gesture commits.
    func dragBackground(baseImage: CGImage, items: [AnnotationItem], moving: AnnotationItem,
                        backdrop: CanvasBackdropStyle, committed: CGImage) -> CGImage {
        switch moving.tool {
        case .crop, .blur, .pixelate, .smartErase:
            return committed
        default:
            return render(baseImage: baseImage, items: items.filter { $0.id != moving.id }, backdrop: backdrop)
        }
    }

    /// The moving item alone on a transparent canvas, so a drag only has to offset it.
    /// Nil for items whose look depends on the pixels beneath them.
    func dragLayer(baseImage: CGImage, items: [AnnotationItem], moving: AnnotationItem) -> CGImage? {
        switch moving.tool {
        case .crop, .blur, .pixelate, .smartErase, .selectMove:
            return nil
        default:
            guard let empty = CGContext(
                data: nil, width: baseImage.width, height: baseImage.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.makeImage() else { return nil }
            return render(baseImage: empty, items: items.filter { $0.tool == .crop } + [moving])
        }
    }

    /// Describes where the source image ends up inside the image `render` produces for the same inputs.
    public func canvasMapping(
        baseWidth: Int,
        baseHeight: Int,
        items: [AnnotationItem],
        backdrop: CanvasBackdropStyle = .none
    ) -> AnnotationCanvasMapping {
        guard baseWidth > 0, baseHeight > 0 else { return .identity }
        let w = CGFloat(baseWidth)
        let h = CGFloat(baseHeight)
        let visible = resolvedCropRect(items: items, width: baseWidth, height: baseHeight)
            ?? CGRect(x: 0, y: 0, width: w, height: h)
        let sourceRect = CGRect(
            x: visible.minX / w,
            y: visible.minY / h,
            width: visible.width / w,
            height: visible.height / h
        )
        guard backdrop != .none else {
            return AnnotationCanvasMapping(sourceRect: sourceRect, contentRect: AnnotationCanvasMapping.identity.contentRect)
        }
        let padding = CGFloat(backdropPadding(contentWidth: Int(visible.width), contentHeight: Int(visible.height)))
        let outW = visible.width + padding * 2
        let outH = visible.height + padding * 2
        return AnnotationCanvasMapping(
            sourceRect: sourceRect,
            contentRect: CGRect(
                x: padding / outW,
                y: padding / outH,
                width: visible.width / outW,
                height: visible.height / outH
            )
        )
    }

    /// Pixel rect (top-left origin) the last crop item keeps, or nil when there is no effective crop.
    private func resolvedCropRect(items: [AnnotationItem], width: Int, height: Int) -> CGRect? {
        guard let cropItem = items.last(where: { $0.tool == .crop }) else { return nil }
        let fullBounds = CGRect(x: 0, y: 0, width: width, height: height)
        let cropRect = denormalizeRect(
            cropItem.boundingRect,
            width: CGFloat(width),
            height: CGFloat(height),
            flipY: false
        ).integral.intersection(fullBounds)
        guard cropRect.width > 12, cropRect.height > 12 else { return nil }
        return cropRect
    }

    private func backdropPadding(contentWidth: Int, contentHeight: Int) -> Int {
        max(64, Int(CGFloat(max(contentWidth, contentHeight)) * 0.065))
    }

    /// Renders all annotation items and optional Studio Backdrop onto the full-resolution Retina CGImage.
    public func render(
        baseImage: CGImage,
        items: [AnnotationItem],
        backdrop: CanvasBackdropStyle = .none
    ) -> CGImage {
        if items.isEmpty && backdrop == .none {
            return baseImage
        }

        let width = baseImage.width
        let height = baseImage.height
        let fullBounds = CGRect(x: 0, y: 0, width: width, height: height)

        var workingImage = baseImage

        // Pass 1: GPU privacy filters (Blur, Pixelate)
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
            if let rendered = Self.ciContext.createCGImage(ciBase, from: fullBounds) {
                workingImage = rendered
            }
        }

        // Pass 2: Vector layers, smart erase, step badges, text, and emojis
        let colorSpace = workingImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        var composited = workingImage

        if let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            ctx.interpolationQuality = .high
            ctx.draw(workingImage, in: fullBounds)

            let scale = max(1.0, CGFloat(width) / 1440.0)

            for item in items where item.tool != .blur && item.tool != .pixelate && item.tool != .crop && item.tool != .selectMove {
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

                case .redact:
                    // Fully opaque, pixel-aligned fill: nothing of the covered text survives.
                    ctx.setFillColor(
                        CGColor(red: item.color.red, green: item.color.green, blue: item.color.blue, alpha: 1.0)
                    )
                    ctx.fill(rect.integral.intersection(fullBounds))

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
                    let radius = max(16.0, item.strokeWidth * 5.0) * scale
                    let badgeRect = CGRect(x: p1.x - radius, y: p1.y - radius, width: radius * 2, height: radius * 2)
                    ctx.setShadow(offset: CGSize(width: 0, height: -2 * scale), blur: 6 * scale, color: CGColor(gray: 0, alpha: 0.35))
                    ctx.setFillColor(strokeColor)
                    ctx.fillEllipse(in: badgeRect)
                    ctx.setShadow(offset: .zero, blur: 0, color: nil)
                    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
                    ctx.setLineWidth(2.2 * scale)
                    ctx.strokeEllipse(in: badgeRect)
                    let label = "\(item.stepIndex ?? 1)"
                    drawCenteredText(label, in: ctx, center: p1, fontSize: radius * 1.05, color: .white, bold: true)

                case .text, .emoji:
                    let text = item.textPayload ?? (item.tool == .emoji ? "🔥" : "Note")
                    let baseSize: CGFloat = item.tool == .emoji ? 11.0 : 6.8
                    let fontSize = max(18.0, item.strokeWidth * baseSize) * scale
                    let nsColor = NSColor(
                        calibratedRed: item.color.red,
                        green: item.color.green,
                        blue: item.color.blue,
                        alpha: item.color.alpha
                    )
                    if item.tool == .text {
                        drawPillBackedText(text, in: ctx, center: p1, fontSize: fontSize, textColor: nsColor, scale: scale)
                    } else {
                        drawCenteredText(text, in: ctx, center: p1, fontSize: fontSize, color: nsColor, bold: true)
                    }

                default:
                    break
                }
                ctx.restoreGState()
            }

            if let img = ctx.makeImage() {
                composited = img
            }
        }

        // Pass 3: Optional Crop
        if let cropRect = resolvedCropRect(items: items, width: width, height: height),
           let cropped = composited.cropping(to: cropRect) {
            composited = cropped
        }

        // Pass 4: Optional Studio Presentation Backdrop (Padding + Rounded Corners + Drop Shadow)
        if backdrop != .none {
            composited = applyStudioBackdrop(to: composited, style: backdrop)
        }

        return composited
    }

    private func applyStudioBackdrop(to image: CGImage, style: CanvasBackdropStyle) -> CGImage {
        let padding = backdropPadding(contentWidth: image.width, contentHeight: image.height)
        let outW = image.width + padding * 2
        let outH = image.height + padding * 2
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }

        let colors: [CGColor] = switch style {
        case .oceanGradient:
            [
                CGColor(red: 0.10, green: 0.44, blue: 0.92, alpha: 1.0),
                CGColor(red: 0.14, green: 0.74, blue: 0.90, alpha: 1.0)
            ]
        case .midnightSlate:
            [
                CGColor(red: 0.11, green: 0.14, blue: 0.21, alpha: 1.0),
                CGColor(red: 0.05, green: 0.07, blue: 0.11, alpha: 1.0)
            ]
        case .sunsetWarm:
            [
                CGColor(red: 0.95, green: 0.36, blue: 0.32, alpha: 1.0),
                CGColor(red: 0.98, green: 0.66, blue: 0.22, alpha: 1.0)
            ]
        case .none:
            [CGColor(gray: 0.1, alpha: 1), CGColor(gray: 0.1, alpha: 1)]
        }

        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: outH),
                end: CGPoint(x: outW, y: 0),
                options: []
            )
        }

        let imgRect = CGRect(x: padding, y: padding, width: image.width, height: image.height)
        let cornerRadius = max(14.0, CGFloat(padding) * 0.26)
        let roundedPath = CGPath(roundedRect: imgRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -CGFloat(padding) * 0.18),
            blur: CGFloat(padding) * 0.48,
            color: CGColor(gray: 0.0, alpha: 0.45)
        )
        ctx.setFillColor(CGColor(gray: 0.1, alpha: 1.0))
        ctx.addPath(roundedPath)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(roundedPath)
        ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(image, in: imgRect)
        ctx.restoreGState()

        return ctx.makeImage() ?? image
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

    private func drawPillBackedText(
        _ string: String,
        in ctx: CGContext,
        center: CGPoint,
        fontSize: CGFloat,
        textColor: NSColor,
        scale: CGFloat
    ) {
        let font = NSFont.boldSystemFont(ofSize: fontSize)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white
        ]
        let attrString = NSAttributedString(string: string, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrString)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)

        let padX = 12.0 * scale
        let padY = 7.0 * scale
        let bgRect = CGRect(
            x: center.x - bounds.width / 2.0 - padX,
            y: center.y - bounds.height / 2.0 - padY,
            width: bounds.width + padX * 2,
            height: bounds.height + padY * 2
        )

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2 * scale), blur: 6 * scale, color: CGColor(gray: 0, alpha: 0.32))
        ctx.setFillColor(textColor.cgColor)
        let pill = CGPath(roundedRect: bgRect, cornerWidth: 8 * scale, cornerHeight: 8 * scale, transform: nil)
        ctx.addPath(pill)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.textPosition = CGPoint(
            x: center.x - bounds.width / 2.0,
            y: center.y - bounds.height / 3.0
        )
        CTLineDraw(line, ctx)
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
