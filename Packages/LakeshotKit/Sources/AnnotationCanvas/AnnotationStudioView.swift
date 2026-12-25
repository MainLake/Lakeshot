import AppKit
import CoreDomain
import LakeshotDesignSystem
import SwiftUI

/// High-contrast, intuitive Annotation Studio supporting layer selection/repositioning, Studio Backdrops, and seamless return navigation.
public struct AnnotationStudioView: View {
    private let originalArtifact: CapturedArtifact
    private let onComplete: (CapturedArtifact, AnnotationCompletionAction) -> Void
    private let sensitiveRegionScanner: SensitiveRegionScanner?
    private let onEditedChange: (Bool) -> Void

    @State private var selectedTool: AnnotationTool
    @State private var selectedColor: RGBAColor = .coralRed
    @State private var strokeThickness: CGFloat = 3.5
    @State private var backdropStyle: CanvasBackdropStyle = .none
    @State private var items: [AnnotationItem] = []
    /// Whole-document snapshots, so undo also reverts moves, recolors, deletions and Reset.
    @State private var history = AnnotationHistory()
    @State private var selectedItemID: UUID?
    @State private var dragBackground: CGImage?
    @State private var dragLayer: CGImage?
    @State private var dragOffset: CGSize = .zero
    @GestureState private var gestureActive = false
    @State private var lastDragNormalized: CGPoint?
    @State private var activeDraft: AnnotationItem?
    @State private var customTextInput: String = "Important"
    @State private var selectedEmoji: String = "🔥"
    @State private var renderedPreview: CGImage
    /// Mapping frozen for the duration of one drag so the gesture stays stable while the preview re-renders.
    @State private var gestureMapping: AnnotationCanvasMapping?

    private let renderer = AnnotationRenderer()
    private let colorPalette: [(name: String, color: RGBAColor)] = [
        ("Red", .coralRed), ("Blue", .lakeBlue), ("Green", .emerald),
        ("Amber", .amber), ("Black", .inkBlack), ("White", .pureWhite)
    ]
    private let quickEmojis: [String] = ["🔥", "✅", "⚠️", "👀", "🚀", "💡", "❤️", "🎯"]

    public enum AnnotationCompletionAction: Sendable {
        case returnToPreviewMenu
        case pinToScreen
        case copyAndClose
        case saveToDisk
        case shareAirDrop
    }

    public init(
        artifact: CapturedArtifact,
        initialTool: AnnotationTool = .arrow,
        sensitiveRegionScanner: SensitiveRegionScanner? = nil,
        onEditedChange: @escaping (Bool) -> Void = { _ in },
        onComplete: @escaping (CapturedArtifact, AnnotationCompletionAction) -> Void
    ) {
        self.originalArtifact = artifact
        self.sensitiveRegionScanner = sensitiveRegionScanner
        self.onEditedChange = onEditedChange
        self.onComplete = onComplete
        self._selectedTool = State(initialValue: initialTool)
        self._renderedPreview = State(initialValue: artifact.image)
    }

    public var body: some View {
        VStack(spacing: 0) {
            primaryToolStrip
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(LakeshotTheme.panelBackground)

            Divider()

            contextualInspectorBar
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(LakeshotTheme.elevatedControlFill)

            Divider()

            GeometryReader { geo in
                ZStack {
                    Color(red: 0.11, green: 0.12, blue: 0.14)

                    let fittedSize = aspectFitSize(
                        imageWidth: CGFloat(renderedPreview.width),
                        imageHeight: CGFloat(renderedPreview.height),
                        in: CGSize(width: max(120, geo.size.width - 44), height: max(120, geo.size.height - 44))
                    )

                    ZStack {
                        Image(decorative: dragBackground ?? renderedPreview, scale: 1.0)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: fittedSize.width, height: fittedSize.height)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .shadow(color: .black.opacity(0.45), radius: 22, x: 0, y: 12)

                        if let selID = selectedItemID,
                           let selItem = items.first(where: { $0.id == selID }) {
                            if dragBackground != nil {
                                dragPreview(item: selItem, canvasSize: fittedSize)
                                    .frame(width: fittedSize.width, height: fittedSize.height)
                                    .clipped()
                            }
                            selectionHighlightOverlay(item: selItem, canvasSize: fittedSize)
                                .frame(width: fittedSize.width, height: fittedSize.height)
                        }

                        if let draft = activeDraft {
                            draftOverlay(draft: draft, canvasSize: fittedSize)
                                .frame(width: fittedSize.width, height: fittedSize.height)
                        }
                    }
                    .frame(width: fittedSize.width, height: fittedSize.height)
                    .contentShape(Rectangle())
                    .gesture(canvasGesture(canvasSize: fittedSize))
                    .onChange(of: gestureActive) { _, active in
                        if !active { finishDrag() }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            bottomNavigationAndExportBar
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(LakeshotTheme.panelBackground)
        }
        .frame(minWidth: 900, minHeight: 440)
        .background(UndoKeyHandler(onUndo: undo, onRedo: redo))
        .onChange(of: !items.isEmpty || backdropStyle != .none) { _, edited in onEditedChange(edited) }
    }

    // MARK: - Top Primary Tool Bar

    private var primaryToolStrip: some View {
        HStack(spacing: 6) {
            ForEach(AnnotationTool.toolbarCases, id: \.self) { tool in
                let isActive = selectedTool == tool
                Button {
                    selectedTool = tool
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tool.systemSymbolName)
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(tool.displayName)
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(isActive ? .white : .primary)
                    .frame(minWidth: 44, idealWidth: 54, maxWidth: 54, minHeight: 42, maxHeight: 42)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isActive ? LakeshotTheme.accentPrimary : LakeshotTheme.elevatedControlFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isActive ? Color.white.opacity(0.25) : Color.primary.opacity(0.10),
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .help(tool.helpDescription)
            }

            Spacer()

            HStack(spacing: 6) {
                Button {
                    undo()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .help("Undo (⌘Z)")
                .disabled(!history.canUndo)

                Button {
                    redo()
                } label: {
                    Label("Redo", systemImage: "arrow.uturn.forward")
                }
                .help("Redo (⇧⌘Z)")
                .disabled(!history.canRedo)

                if !items.isEmpty {
                    Button(role: .destructive) {
                        history.record(items)
                        items.removeAll()
                        selectedItemID = nil
                        refreshPreview()
                    } label: {
                        Text("Reset")
                    }
                }
            }
            .labelStyle(.iconOnly)
            .fixedSize()
        }
    }

    // MARK: - Secondary Inspector Bar (Clear Options + Tool Hint)

    private var contextualInspectorBar: some View {
        HStack(spacing: 14) {
            // Color Swatches
            HStack(spacing: 7) {
                ForEach(colorPalette, id: \.name) { name, color in
                    Button {
                        selectedColor = color
                        updateSelectedItemColor(color)
                    } label: {
                        Circle()
                            .fill(Color(red: color.red, green: color.green, blue: color.blue))
                            .frame(width: 20, height: 20)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        selectedColor == color ? LakeshotTheme.accentPrimary : Color.primary.opacity(0.28),
                                        lineWidth: selectedColor == color ? 2.5 : 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .help(name)
                    .accessibilityLabel("\(name) color")
                    .accessibilityAddTraits(selectedColor == color ? .isSelected : [])
                }
            }

            Divider().frame(height: 20)

            // Size / Thickness Picker
            HStack(spacing: 6) {
                Picker("Size", selection: $strokeThickness) {
                    Text("Thin").tag(CGFloat(2.2))
                    Text("Medium").tag(CGFloat(3.5))
                    Text("Bold").tag(CGFloat(5.5))
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 165)
            }

            // Scrolls on small displays instead of forcing a wider window.
            ScrollView(.horizontal, showsIndicators: false) {
                toolOptions
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .frame(maxWidth: .infinity, maxHeight: 32)
            .layoutPriority(-1)

            if let sensitiveRegionScanner {
                AutoRedactButton(image: originalArtifact.image, existingItems: items, scanner: sensitiveRegionScanner) { newItems in
                    history.record(items)
                    items.append(contentsOf: newItems)
                    refreshPreview()
                }
                Divider().frame(height: 20)
            }

            // Studio Backdrop Beautifier
            HStack(spacing: 6) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 12))
                    .foregroundStyle(LakeshotTheme.accentPrimary)
                Picker("Frame:", selection: $backdropStyle) {
                    ForEach(CanvasBackdropStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .labelsHidden()
                .help("Background frame")
                .frame(width: 165)
                .onChange(of: backdropStyle) { _, _ in
                    refreshPreview()
                }
            }
        }
    }

    private var toolOptions: some View {
        HStack(spacing: 14) {
            if selectedTool == .emoji {
                Divider().frame(height: 20)
                HStack(spacing: 4) {
                    ForEach(quickEmojis, id: \.self) { emoji in
                        Button(emoji) {
                            selectedEmoji = emoji
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 17))
                        .padding(4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(selectedEmoji == emoji ? LakeshotTheme.accentPrimary.opacity(0.25) : Color.clear)
                        )
                    }
                }
            } else if selectedTool == .text {
                Divider().frame(height: 20)
                HStack(spacing: 6) {
                    Text("Label:")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("Enter text...", text: $customTextInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 190)
                        .onChange(of: customTextInput) { _, newValue in
                            if let selID = selectedItemID,
                               let idx = items.firstIndex(where: { $0.id == selID && $0.tool == .text }),
                               items[idx].textPayload != newValue {
                                history.record(items, coalescing: "text-\(selID)")
                                items[idx].textPayload = newValue.isEmpty ? "Note" : newValue
                                refreshPreview()
                            }
                        }
                }
            }
            if let selID = selectedItemID {
                Divider().frame(height: 20)
                Button(role: .destructive) {
                    history.record(items)
                    items.removeAll { $0.id == selID }
                    selectedItemID = nil
                    refreshPreview()
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .controlSize(.small)
                .help("Delete the selected annotation (⌫)")
                // While typing a label, Delete belongs to the text field.
                .keyboardShortcut(selectedTool == .text ? nil : KeyboardShortcut(.delete, modifiers: []))
            }
        }
    }

    // MARK: - Bottom Bar with Full Return Navigation

    private var bottomNavigationAndExportBar: some View {
        HStack(spacing: 10) {
            Button {
                finalize(.returnToPreviewMenu)
            } label: {
                Label("Back to Preview", systemImage: "chevron.left")
            }
            .help("Return edited capture to the movable floating preview card")

            Button {
                finalize(.pinToScreen)
            } label: {
                Label("Pin on Screen", systemImage: "pin.fill")
            }
            .help("Float this capture on top of your workspace as a movable reference")

            Text(selectedTool.helpDescription)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.leading, 6)

            Spacer()

            Button("AirDrop") {
                finalize(.shareAirDrop)
            }

            Button("Save") {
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
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Interactive Drawing & Layer Moving Gesture

    private func canvasGesture(canvasSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($gestureActive) { _, active, _ in active = true }
            .onChanged { value in
                // The preview shows the image after crop and backdrop, but items live in source-image
                // coordinates, so convert what the pointer touches back to the source image.
                let mapping = gestureMapping ?? currentMapping
                if gestureMapping == nil {
                    gestureMapping = mapping
                }
                let startNorm = mapping.toSource(normalize(point: value.startLocation, in: canvasSize))
                let currentNorm = mapping.toSource(normalize(point: value.location, in: canvasSize))

                // Direct Drag-to-Move on any existing Text / Emoji / Step badge (or any item in Move mode)!
                if lastDragNormalized == nil && activeDraft == nil {
                    if selectedTool == .selectMove, let hitID = hitTestAnnotation(at: startNorm) {
                        selectedItemID = hitID
                        lastDragNormalized = startNorm
                        syncTextInspectorIfNeeded(for: hitID)
                    } else if (selectedTool == .text || selectedTool == .emoji || selectedTool == .stepCounter),
                              let hitID = hitTestPointItem(at: startNorm) {
                        selectedItemID = hitID
                        lastDragNormalized = startNorm
                        syncTextInspectorIfNeeded(for: hitID)
                    }
                }

                if lastDragNormalized != nil {
                    if let selID = selectedItemID,
                       let prev = lastDragNormalized,
                       let index = items.firstIndex(where: { $0.id == selID }) {
                        guard currentNorm != prev else { return }
                        if dragBackground == nil {
                            history.record(items)
                            dragLayer = renderer.dragLayer(
                                baseImage: originalArtifact.image, items: items, moving: items[index]
                            )
                            dragBackground = renderer.dragBackground(
                                baseImage: originalArtifact.image, items: items, moving: items[index],
                                backdrop: backdropStyle, committed: renderedPreview
                            )
                        }
                        let dx = currentNorm.x - prev.x
                        let dy = currentNorm.y - prev.y
                        let before = items[index].startPoint
                        items[index].translate(dx: dx, dy: dy)
                        dragOffset.width += items[index].startPoint.x - before.x
                        dragOffset.height += items[index].startPoint.y - before.y
                        lastDragNormalized = currentNorm
                    }
                    return
                }

                if selectedTool == .selectMove {
                    selectedItemID = nil
                    return
                }

                if selectedTool == .stepCounter || selectedTool == .emoji || selectedTool == .text {
                    activeDraft = AnnotationItem(
                        tool: selectedTool,
                        startPoint: currentNorm,
                        endPoint: currentNorm,
                        color: selectedColor,
                        strokeWidth: strokeThickness,
                        textPayload: selectedTool == .emoji ? selectedEmoji : (customTextInput.isEmpty ? "Note" : customTextInput),
                        stepIndex: nextStepNumber
                    )
                } else {
                    activeDraft = AnnotationItem(
                        tool: selectedTool,
                        startPoint: startNorm,
                        endPoint: currentNorm,
                        color: selectedColor,
                        strokeWidth: strokeThickness
                    )
                }
            }
            .onEnded { _ in
                defer { finishDrag() }
                if lastDragNormalized != nil || selectedTool == .selectMove { return }

                guard let draft = activeDraft else { return }
                activeDraft = nil
                // A plain click with a shape tool would add an invisible layer (and hide an earlier crop).
                guard draft.isVisible(inImageOfWidth: originalArtifact.image.width, height: originalArtifact.image.height) else {
                    return
                }
                history.record(items)
                items.append(draft)
                selectedItemID = draft.id
                refreshPreview()
            }
    }

    private func finishDrag() {
        gestureMapping = nil
        lastDragNormalized = nil
        activeDraft = nil
        if dragBackground != nil {
            dragBackground = nil
            dragLayer = nil
            dragOffset = .zero
            refreshPreview()
        }
    }

    private func hitTestPointItem(at normPoint: CGPoint) -> UUID? {
        for item in items.reversed() where item.tool == .text || item.tool == .emoji || item.tool == .stepCounter {
            let expanded = item.boundingRect.insetBy(dx: -0.035, dy: -0.035)
            if expanded.contains(normPoint) {
                return item.id
            }
        }
        return nil
    }

    private func syncTextInspectorIfNeeded(for id: UUID) {
        if let item = items.first(where: { $0.id == id && $0.tool == .text }),
           let payload = item.textPayload {
            customTextInput = payload
        }
    }

    private func hitTestAnnotation(at normPoint: CGPoint) -> UUID? {
        for item in items.reversed() {
            let expanded = item.boundingRect.insetBy(dx: -0.02, dy: -0.02)
            if expanded.contains(normPoint) {
                return item.id
            }
        }
        return nil
    }

    private func updateSelectedItemColor(_ color: RGBAColor) {
        guard selectedTool == .selectMove,
              let selID = selectedItemID,
              let idx = items.firstIndex(where: { $0.id == selID }) else { return }
        history.record(items)
        items[idx].color = color
        refreshPreview()
    }

    @ViewBuilder
    private func selectionHighlightOverlay(item: AnnotationItem, canvasSize: CGSize) -> some View {
        let mapping = gestureMapping ?? currentMapping
        let box = item.boundingRect
        let topLeft = mapping.toOutput(CGPoint(x: box.minX, y: box.minY))
        let bottomRight = mapping.toOutput(CGPoint(x: box.maxX, y: box.maxY))
        let rect = CGRect(
            x: topLeft.x * canvasSize.width,
            y: topLeft.y * canvasSize.height,
            width: (bottomRight.x - topLeft.x) * canvasSize.width,
            height: (bottomRight.y - topLeft.y) * canvasSize.height
        ).insetBy(dx: -6, dy: -6)

        Canvas { context, _ in
            context.stroke(
                Path(roundedRect: rect, cornerRadius: 6),
                with: .color(LakeshotTheme.accentPrimary),
                style: StrokeStyle(lineWidth: 2, dash: [5, 3])
            )
        }
        .allowsHitTesting(false)
    }

    /// Moves the pre-rendered layer of the dragged item; other tools fall back to the outline overlay.
    @ViewBuilder
    private func dragPreview(item: AnnotationItem, canvasSize: CGSize) -> some View {
        if let dragLayer {
            let mapping = gestureMapping ?? currentMapping
            let content = CGSize(width: mapping.contentRect.width * canvasSize.width,
                                 height: mapping.contentRect.height * canvasSize.height)
            Image(decorative: dragLayer, scale: 1.0)
                .resizable()
                .frame(width: content.width, height: content.height)
                .position(
                    x: mapping.contentRect.midX * canvasSize.width + dragOffset.width / mapping.sourceRect.width * content.width,
                    y: mapping.contentRect.midY * canvasSize.height + dragOffset.height / mapping.sourceRect.height * content.height
                )
        } else {
            draftOverlay(draft: item, canvasSize: canvasSize)
        }
    }

    @ViewBuilder
    private func draftOverlay(draft: AnnotationItem, canvasSize: CGSize) -> some View {
        let mapping = gestureMapping ?? currentMapping
        let startOut = mapping.toOutput(draft.startPoint)
        let endOut = mapping.toOutput(draft.endPoint)
        Canvas { context, size in
            let p1 = CGPoint(x: startOut.x * size.width, y: startOut.y * size.height)
            let p2 = CGPoint(x: endOut.x * size.width, y: endOut.y * size.height)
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
                    lineWidth: draft.tool == .highlighter ? 18 : draft.strokeWidth
                )
            case .rectangle, .blur, .pixelate, .smartErase, .crop, .redact:
                let path = Path(roundedRect: rect, cornerRadius: 6)
                context.stroke(
                    path,
                    with: .color(draft.tool == .crop ? .white : strokeColor),
                    style: StrokeStyle(lineWidth: 2.2, dash: draft.tool == .crop || draft.tool == .blur ? [6, 4] : [])
                )
            case .ellipse:
                context.stroke(Path(ellipseIn: rect), with: .color(strokeColor), lineWidth: draft.strokeWidth)
            case .stepCounter:
                let badge = CGRect(x: p1.x - 15, y: p1.y - 15, width: 30, height: 30)
                context.fill(Path(ellipseIn: badge), with: .color(strokeColor))
            case .text, .emoji:
                let label = draft.textPayload ?? "🔥"
                context.draw(Text(label).font(.system(size: 22, weight: .bold)), at: p1)
            case .selectMove:
                break
            }
        }
        .allowsHitTesting(false)
    }

    private var nextStepNumber: Int {
        (items.filter { $0.tool == .stepCounter }.compactMap(\.stepIndex).max() ?? 0) + 1
    }

    private func undo() {
        guard let previous = history.undo(current: items) else { return }
        restore(previous)
    }

    private func redo() {
        guard let next = history.redo(current: items) else { return }
        restore(next)
    }

    private func restore(_ restored: [AnnotationItem]) {
        items = restored
        if !restored.contains(where: { $0.id == selectedItemID }) { selectedItemID = nil }
        refreshPreview()
    }

    private func refreshPreview() {
        renderedPreview = renderer.render(
            baseImage: originalArtifact.image,
            items: items,
            backdrop: backdropStyle
        )
    }

    private func finalize(_ action: AnnotationCompletionAction) {
        let finalImage = renderer.render(
            baseImage: originalArtifact.image,
            items: items,
            backdrop: backdropStyle
        )
        let updated = CapturedArtifact(
            image: finalImage,
            mode: originalArtifact.mode,
            scaleFactor: originalArtifact.scaleFactor,
            suggestedFilename: originalArtifact.suggestedFilename
        )
        onComplete(updated, action)
    }

    /// How the preview currently on screen relates to the source image.
    private var currentMapping: AnnotationCanvasMapping {
        renderer.canvasMapping(
            baseWidth: originalArtifact.image.width,
            baseHeight: originalArtifact.image.height,
            items: items,
            backdrop: backdropStyle
        )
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
