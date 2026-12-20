import AppKit
import CoreDomain
import LakeshotDesignSystem
import SwiftUI

/// Fast, non-destructive interactive Annotation Studio view.
public struct AnnotationStudioView: View {
    private let originalArtifact: CapturedArtifact
    private let onComplete: (CapturedArtifact, AnnotationCompletionAction) -> Void

    @State private var selectedTool: AnnotationTool = .arrow
    @State private var selectedColor: RGBAColor = .coralRed
    @State private var items: [AnnotationItem] = []
    @State private var redoStack: [AnnotationItem] = []
    @State private var activeDraft: AnnotationItem?
    @State private var nextStepNumber: Int = 1
    @State private var customTextInput: String = ""
    @State private var selectedEmoji: String = "🔥"
    @State private var renderedPreview: CGImage

    private let renderer = AnnotationRenderer()
    private let colorPalette: [RGBAColor] = [.coralRed, .lakeBlue, .emerald, .amber, .pureWhite]
    private let quickEmojis: [String] = ["🔥", "✅", "⚠️", "👀", "🚀", "💡", "❤️", "🎯"]

    public enum AnnotationCompletionAction: Sendable {
        case copyAndClose
        case saveToDisk
        case shareAirDrop
    }

    public init(
        artifact: CapturedArtifact,
        onComplete: @escaping (CapturedArtifact, AnnotationCompletionAction) -> Void
    ) {
        self.originalArtifact = artifact
        self.onComplete = onComplete
        self._renderedPreview = State(initialValue: artifact.image)
    }

    public var body: some View {
        VStack(spacing: 0) {
            topToolbar
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)

            Divider()

            GeometryReader { geo in
                ZStack {
                    Color(nsColor: .underPageBackgroundColor)

                    let fittedSize = aspectFitSize(
                        imageWidth: CGFloat(renderedPreview.width),
                        imageHeight: CGFloat(renderedPreview.height),
                        in: CGSize(width: max(100, geo.size.width - 36), height: max(100, geo.size.height - 36))
                    )

                    ZStack {
                        Image(decorative: renderedPreview, scale: 1.0)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: fittedSize.width, height: fittedSize.height)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .shadow(color: .black.opacity(0.28), radius: 18, x: 0, y: 10)

                        if let draft = activeDraft {
                            draftOverlay(draft: draft, canvasSize: fittedSize)
                                .frame(width: fittedSize.width, height: fittedSize.height)
                        }
                    }
                    .frame(width: fittedSize.width, height: fittedSize.height)
                    .contentShape(Rectangle())
                    .gesture(drawingGesture(canvasSize: fittedSize))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()
            bottomBar
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)
        }
        .frame(minWidth: 880, minHeight: 580)
    }

    private var topToolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(AnnotationTool.allCases, id: \.self) { tool in
                    Button {
                        selectedTool = tool
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: tool.systemSymbolName)
                                .font(.system(size: 13, weight: .semibold))
                            Text(tool.displayName)
                                .font(.system(size: 10, weight: .medium))
                        }
                        .frame(width: 52, height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selectedTool == tool ? LakeshotTheme.accentPrimary.opacity(0.22) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(
                                    selectedTool == tool ? LakeshotTheme.accentPrimary : Color.clear,
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().frame(height: 28)

            HStack(spacing: 7) {
                ForEach(Array(colorPalette.enumerated()), id: \.offset) { _, color in
                    Circle()
                        .fill(Color(red: color.red, green: color.green, blue: color.blue))
                        .frame(width: 18, height: 18)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white, lineWidth: selectedColor == color ? 2.5 : 0.6)
                        )
                        .onTapGesture {
                            selectedColor = color
                        }
                }
            }

            if selectedTool == .emoji {
                Divider().frame(height: 28)
                HStack(spacing: 4) {
                    ForEach(quickEmojis, id: \.self) { emoji in
                        Button(emoji) {
                            selectedEmoji = emoji
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 16))
                        .padding(4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(selectedEmoji == emoji ? Color.primary.opacity(0.14) : Color.clear)
                        )
                    }
                }
            } else if selectedTool == .text {
                Divider().frame(height: 28)
                TextField("Type label before clicking...", text: $customTextInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
            }

            Spacer()

            HStack(spacing: 6) {
                Button {
                    undo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .disabled(items.isEmpty)
                .help("Undo")

                Button {
                    redo()
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                }
                .disabled(redoStack.isEmpty)
                .help("Redo")
            }
        }
    }

    private var bottomBar: some View {
        HStack {
            Text("\(renderedPreview.width) × \(renderedPreview.height) px · Non-Destructive GPU Canvas")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)

            Spacer()

            HStack(spacing: 10) {
                Button("AirDrop") {
                    finalize(.shareAirDrop)
                }

                Button("Save File...") {
                    finalize(.saveToDisk)
                }

                Button {
                    finalize(.copyAndClose)
                } label: {
                    Label("Copy & Done", systemImage: "doc.on.doc.fill")
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(LakeshotTheme.accentPrimary)
            }
        }
    }

    private func drawingGesture(canvasSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let startNorm = normalize(point: value.startLocation, in: canvasSize)
                let currentNorm = normalize(point: value.location, in: canvasSize)

                if selectedTool == .stepCounter || selectedTool == .emoji || selectedTool == .text {
                    activeDraft = AnnotationItem(
                        tool: selectedTool,
                        startPoint: currentNorm,
                        endPoint: currentNorm,
                        color: selectedColor,
                        textPayload: selectedTool == .emoji ? selectedEmoji : (customTextInput.isEmpty ? "Label" : customTextInput),
                        stepIndex: nextStepNumber
                    )
                } else {
                    activeDraft = AnnotationItem(
                        tool: selectedTool,
                        startPoint: startNorm,
                        endPoint: currentNorm,
                        color: selectedColor
                    )
                }
            }
            .onEnded { _ in
                guard let draft = activeDraft else { return }
                activeDraft = nil
                items.append(draft)
                redoStack.removeAll()
                if draft.tool == .stepCounter {
                    nextStepNumber += 1
                }
                refreshPreview()
            }
    }

    @ViewBuilder
    private func draftOverlay(draft: AnnotationItem, canvasSize: CGSize) -> some View {
        Canvas { context, size in
            let p1 = CGPoint(x: draft.startPoint.x * size.width, y: draft.startPoint.y * size.height)
            let p2 = CGPoint(x: draft.endPoint.x * size.width, y: draft.endPoint.y * size.height)
            let rect = CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            )
            let strokeColor = Color(red: draft.color.red, green: draft.color.green, blue: draft.color.blue)

            switch draft.tool {
            case .arrow, .highlighter:
                var path = Path()
                path.move(to: p1)
                path.addLine(to: p2)
                context.stroke(
                    path,
                    with: .color(strokeColor.opacity(draft.tool == .highlighter ? 0.4 : 0.95)),
                    lineWidth: draft.tool == .highlighter ? 18 : 3.5
                )
            case .rectangle, .blur, .pixelate, .smartErase, .crop:
                let path = Path(roundedRect: rect, cornerRadius: 6)
                context.stroke(
                    path,
                    with: .color(draft.tool == .crop ? .white : strokeColor),
                    style: StrokeStyle(lineWidth: 2, dash: draft.tool == .crop || draft.tool == .blur ? [6, 4] : [])
                )
            case .ellipse:
                context.stroke(Path(ellipseIn: rect), with: .color(strokeColor), lineWidth: 3)
            case .stepCounter:
                let badge = CGRect(x: p1.x - 14, y: p1.y - 14, width: 28, height: 28)
                context.fill(Path(ellipseIn: badge), with: .color(strokeColor))
            case .text, .emoji:
                let label = draft.textPayload ?? "🔥"
                context.draw(Text(label).font(.system(size: 22, weight: .bold)), at: p1)
            }
        }
        .allowsHitTesting(false)
    }

    private func undo() {
        guard let last = items.popLast() else { return }
        redoStack.append(last)
        if last.tool == .stepCounter {
            nextStepNumber = max(1, nextStepNumber - 1)
        }
        refreshPreview()
    }

    private func redo() {
        guard let item = redoStack.popLast() else { return }
        items.append(item)
        if item.tool == .stepCounter {
            nextStepNumber += 1
        }
        refreshPreview()
    }

    private func refreshPreview() {
        renderedPreview = renderer.render(baseImage: originalArtifact.image, items: items)
    }

    private func finalize(_ action: AnnotationCompletionAction) {
        let finalImage = renderer.render(baseImage: originalArtifact.image, items: items)
        let updated = CapturedArtifact(
            image: finalImage,
            mode: originalArtifact.mode,
            scaleFactor: originalArtifact.scaleFactor,
            suggestedFilename: originalArtifact.suggestedFilename + " Edited"
        )
        onComplete(updated, action)
    }

    private func normalize(point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(
            x: min(1.0, max(0.0, point.x / max(1, size.width))),
            y: min(1.0, max(0.0, point.y / max(1, size.height)))
        )
    }

    private func aspectFitSize(imageWidth: CGFloat, imageHeight: CGFloat, in container: CGSize) -> CGSize {
        guard imageWidth > 0, imageHeight > 0 else { return container }
        let scale = min(container.width / imageWidth, container.height / imageHeight)
        return CGSize(width: imageWidth * scale, height: imageHeight * scale)
    }
}
