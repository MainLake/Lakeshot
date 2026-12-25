import AppKit
import CoreDomain
import LakeshotDesignSystem
import SwiftUI

/// Interactive Live-Text / Positional OCR Studio:
/// Allows users to click individual detected text blocks on the image, drag/move a freeform region box
/// over any part of the image to extract only text at that position, edit the text, and copy plain text cleanly.
public struct OCRStudioInspectorView: View {
    public enum CompletionAction: Sendable {
        case copyText(String, closeWindow: Bool)
        case backToImagePreview
        case close
    }

    private let artifact: CapturedArtifact
    private let blocks: [OCRTextBlock]
    private let onAction: (CompletionAction) -> Void

    @State private var selectedBlockIDs: Set<UUID>
    @State private var editableText: String
    @State private var regionBox: CGRect?
    @State private var isMovingExistingBox = false
    @State private var dragLastNormPoint: CGPoint?
    /// What is on the clipboard, so the badge disappears as soon as the text is edited.
    @State private var copiedText: String

    public init(
        artifact: CapturedArtifact,
        blocks: [OCRTextBlock],
        onAction: @escaping (CompletionAction) -> Void
    ) {
        self.artifact = artifact
        self.blocks = blocks
        self.onAction = onAction
        let allIDs = Set(blocks.map(\.id))
        self._selectedBlockIDs = State(initialValue: allIDs)
        let text = blocks.map(\.text).joined(separator: "\n")
        self._editableText = State(initialValue: text)
        self._copiedText = State(initialValue: text)
    }

    public var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(LakeshotTheme.panelBackground)

            Divider()

            HSplitView {
                interactiveImageRegionPane
                    .frame(minWidth: 380, idealWidth: 560)

                extractedTextEditorPane
                    .frame(minWidth: 280, idealWidth: 380)
            }

            Divider()

            bottomFooterBar
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(LakeshotTheme.panelBackground)
        }
        .frame(minWidth: 720, minHeight: 400)
    }

    private var topHeaderBar: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LakeshotTheme.brandGradient)
                    .frame(width: 30, height: 30)
                Image(systemName: "text.viewfinder")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    Text("Copy Text from Image")
                        .font(.system(size: 15.5, weight: .bold))

                    if copiedText == editableText && !editableText.isEmpty {
                        Text("Copied to clipboard")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(LakeshotTheme.successEmerald))
                    }
                }
                Text("Click a highlighted block, or drag a box over the text you want. Drag inside the box to move it.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Select All Text") {
                regionBox = nil
                selectedBlockIDs = Set(blocks.map(\.id))
                syncTextAndCopy()
            }
            .disabled(blocks.isEmpty)

            if regionBox != nil || selectedBlockIDs.count < blocks.count {
                Button("Clear Selection") {
                    regionBox = nil
                    selectedBlockIDs.removeAll()
                    editableText = ""
                }
            }
        }
    }

    private var interactiveImageRegionPane: some View {
        GeometryReader { geo in
            ZStack {
                Color(red: 0.11, green: 0.12, blue: 0.15)

                let canvasSize = aspectFitSize(
                    imageWidth: CGFloat(artifact.pixelWidth),
                    imageHeight: CGFloat(artifact.pixelHeight),
                    in: CGSize(width: max(120, geo.size.width - 32), height: max(120, geo.size.height - 32))
                )

                ZStack(alignment: .topLeading) {
                    Image(decorative: artifact.image, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: canvasSize.width, height: canvasSize.height)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    // Highlight every detected text block at its exact image coordinates
                    ForEach(blocks) { block in
                        let isSelected = selectedBlockIDs.contains(block.id)
                        let rect = CGRect(
                            x: block.normalizedRect.minX * canvasSize.width,
                            y: block.normalizedRect.minY * canvasSize.height,
                            width: block.normalizedRect.width * canvasSize.width,
                            height: block.normalizedRect.height * canvasSize.height
                        )

                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(isSelected ? LakeshotTheme.accentPrimary.opacity(0.24) : Color.yellow.opacity(0.08))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? LakeshotTheme.accentPrimary : Color.white.opacity(0.45),
                                        lineWidth: isSelected ? 2 : 1
                                    )
                            )
                            .frame(width: max(8, rect.width + 4), height: max(8, rect.height + 4))
                            .position(x: rect.midX, y: rect.midY)
                            .onTapGesture {
                                toggleSingleBlock(block.id)
                            }
                            .help(block.text)
                    }

                    // Draggable & Movable Freeform Text Capture Box
                    if let box = regionBox {
                        let pxBox = CGRect(
                            x: box.minX * canvasSize.width,
                            y: box.minY * canvasSize.height,
                            width: box.width * canvasSize.width,
                            height: box.height * canvasSize.height
                        )

                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(LakeshotTheme.successEmerald.opacity(0.12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(
                                        LakeshotTheme.successEmerald,
                                        style: StrokeStyle(lineWidth: 2.2, dash: [6, 4])
                                    )
                            )
                            .overlay(alignment: .topLeading) {
                                Text("Drag inside to move text capture region")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(LakeshotTheme.successEmerald))
                                    .offset(x: 4, y: -22)
                            }
                            .frame(width: pxBox.width, height: pxBox.height)
                            .position(x: pxBox.midX, y: pxBox.midY)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: canvasSize.width, height: canvasSize.height)
                .contentShape(Rectangle())
                .gesture(regionDragOrMoveGesture(canvasSize: canvasSize))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var extractedTextEditorPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("TEXT (\(selectedBlockIDs.count) OF \(blocks.count) BLOCKS)")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(editableText.count) chars")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            if blocks.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("No readable text detected in this image")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TextEditor(text: $editableText)
                    .font(.system(size: 13, design: .monospaced))
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(LakeshotTheme.elevatedControlFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                    )
            }
        }
        .padding(14)
        .background(LakeshotTheme.panelBackground)
    }

    private var bottomFooterBar: some View {
        HStack(spacing: 10) {
            Button {
                onAction(.backToImagePreview)
            } label: {
                Label("Switch to Image Preview", systemImage: "photo")
            }

            Spacer()

            Button("Copy Text") {
                copiedText = editableText
                onAction(.copyText(editableText, closeWindow: false))
            }
            .disabled(editableText.isEmpty)

            Button {
                onAction(.copyText(editableText, closeWindow: true))
            } label: {
                Label("Copy Text & Done", systemImage: "doc.on.doc.fill")
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(LakeshotTheme.accentPrimary)
            .disabled(editableText.isEmpty)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func toggleSingleBlock(_ id: UUID) {
        regionBox = nil
        if selectedBlockIDs.contains(id) {
            selectedBlockIDs.remove(id)
        } else {
            selectedBlockIDs.insert(id)
        }
        syncTextAndCopy()
    }

    private func regionDragOrMoveGesture(canvasSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                let startNorm = normalize(value.startLocation, in: canvasSize)
                let currentNorm = normalize(value.location, in: canvasSize)

                if dragLastNormPoint == nil {
                    if let existing = regionBox, existing.contains(startNorm) {
                        isMovingExistingBox = true
                    } else {
                        isMovingExistingBox = false
                    }
                    dragLastNormPoint = startNorm
                }

                if isMovingExistingBox, var box = regionBox, let prev = dragLastNormPoint {
                    let dx = currentNorm.x - prev.x
                    let dy = currentNorm.y - prev.y
                    box.origin.x = min(max(0.0, box.origin.x + dx), 1.0 - box.width)
                    box.origin.y = min(max(0.0, box.origin.y + dy), 1.0 - box.height)
                    regionBox = box
                    dragLastNormPoint = currentNorm
                    updateSelectedBlocksInside(box)
                } else {
                    let newBox = CGRect(
                        x: min(startNorm.x, currentNorm.x),
                        y: min(startNorm.y, currentNorm.y),
                        width: abs(currentNorm.x - startNorm.x),
                        height: abs(currentNorm.y - startNorm.y)
                    )
                    regionBox = newBox
                    updateSelectedBlocksInside(newBox)
                }
            }
            .onEnded { _ in
                dragLastNormPoint = nil
                isMovingExistingBox = false
                syncTextAndCopy()
            }
    }

    private func updateSelectedBlocksInside(_ box: CGRect) {
        let matching = blocks.filter { block in
            let intersection = block.normalizedRect.intersection(box)
            guard !intersection.isNull, !intersection.isEmpty else { return false }
            let blockArea = max(0.0001, block.normalizedRect.width * block.normalizedRect.height)
            let overlapArea = intersection.width * intersection.height
            return (overlapArea / blockArea) >= 0.25
        }
        selectedBlockIDs = Set(matching.map(\.id))
        editableText = blocks
            .filter { selectedBlockIDs.contains($0.id) }
            .map(\.text)
            .joined(separator: "\n")
    }

    private func syncTextAndCopy() {
        editableText = blocks
            .filter { selectedBlockIDs.contains($0.id) }
            .map(\.text)
            .joined(separator: "\n")
        if !editableText.isEmpty {
            copiedText = editableText
            onAction(.copyText(editableText, closeWindow: false))
        }
    }

    private func normalize(_ pt: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(
            x: min(1.0, max(0.0, pt.x / max(1, size.width))),
            y: min(1.0, max(0.0, pt.y / max(1, size.height)))
        )
    }

    private func aspectFitSize(imageWidth: CGFloat, imageHeight: CGFloat, in container: CGSize) -> CGSize {
        guard imageWidth > 0, imageHeight > 0 else { return container }
        let scale = min(container.width / imageWidth, container.height / imageHeight)
        return CGSize(width: imageWidth * scale, height: imageHeight * scale)
    }
}
