import CoreDomain
import CoreGraphics
import ImageIO
import LakeshotDesignSystem
import SwiftUI

/// Compact "RECENT" row for the menu bar popover: the latest captures as small thumbnails.
/// Click reopens the floating preview card; the context menu offers Copy, Save, Edit and Delete.
/// Thumbnails are decoded from disk only while the popover is on screen.
struct RecentCapturesStrip: View {
    static let visibleLimit = 6
    private static let thumbnailSize = CGSize(width: 49, height: 36)

    let coordinator: LakeshotCoordinator

    @State private var isConfirmingClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("RECENT")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.secondary)

                Spacer()

                Button(isConfirmingClear ? "Delete all \(coordinator.recentCaptures.count)?" : "Clear") {
                    if isConfirmingClear {
                        coordinator.clearCaptureHistory()
                    } else {
                        isConfirmingClear = true
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isConfirmingClear ? LakeshotTheme.recordingRed : LakeshotTheme.accentPrimary)
                .help("Delete every capture kept in the recent history")
            }
            .padding(.horizontal, 2)

            HStack(spacing: 6) {
                ForEach(coordinator.recentCaptures.prefix(Self.visibleLimit)) { entry in
                    thumbnailButton(for: entry)
                }
                Spacer(minLength: 0)
            }
        }
        .task(id: isConfirmingClear) {
            // The confirmation quietly reverts if the second click never comes.
            guard isConfirmingClear else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled {
                isConfirmingClear = false
            }
        }
    }

    private func thumbnailButton(for entry: CaptureHistoryEntry) -> some View {
        Button {
            coordinator.reopenRecentCapture(entry)
        } label: {
            RecentCaptureThumbnail(
                entryID: entry.id,
                fileURL: coordinator.recentCaptureThumbnailURL(for: entry)
            )
            .frame(width: Self.thumbnailSize.width, height: Self.thumbnailSize.height)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("\(entry.suggestedFilename) · \(entry.pixelWidth)×\(entry.pixelHeight) px — click to reopen the preview")
        .accessibilityLabel("Recent capture \(entry.suggestedFilename)")
        .contextMenu {
            Button("Copy") { coordinator.copyRecentCapture(entry) }
            Button("Save") { coordinator.saveRecentCapture(entry) }
            Button("Edit") { coordinator.editRecentCapture(entry) }
            Divider()
            Button("Delete", role: .destructive) { coordinator.deleteRecentCapture(entry) }
        }
    }
}

/// Decodes one small thumbnail file off the main actor when it first appears.
private struct RecentCaptureThumbnail: View {
    let entryID: UUID
    let fileURL: URL?

    @State private var image: CGImage?

    var body: some View {
        ZStack {
            LakeshotTheme.elevatedControlFill

            if let image {
                Image(decorative: image, scale: 2.0)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: entryID) {
            guard let fileURL else { return }
            image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else { return nil }
                return CGImageSourceCreateImageAtIndex(source, 0, nil)
            }.value
        }
    }
}
