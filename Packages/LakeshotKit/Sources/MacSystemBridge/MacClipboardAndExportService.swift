import AppKit
import CoreDomain
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Native macOS clipboard, hardware ImageIO encoder (PNG/JPEG/HEIC), Drag & Drop file writer, and offline Neural Engine OCR.
public final class MacClipboardAndExportService: ClipboardAndExportServiceProtocol, Sendable {
    private let pasteboardName: NSPasteboard.Name?

    public init(pasteboardName: NSPasteboard.Name? = nil) {
        self.pasteboardName = pasteboardName
    }

    /// Scratch folder holding the files handed to Drag & Drop and AirDrop.
    public static var temporaryDragBufferURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("LakeshotDragBuffer", isDirectory: true)
    }

    /// Deletes drag files left behind by earlier sessions. Call once at launch, before any capture.
    public static func purgeTemporaryDragBuffer(at folderURL: URL = MacClipboardAndExportService.temporaryDragBufferURL) {
        try? FileManager.default.removeItem(at: folderURL)
    }

    private var targetPasteboard: NSPasteboard {
        if let pasteboardName {
            return NSPasteboard(name: pasteboardName)
        }
        return NSPasteboard.general
    }

    public func copyImageToClipboard(_ artifact: CapturedArtifact) throws {
        let data = try encodeImage(artifact.image, format: .png, scaleFactor: artifact.scaleFactor)
        guard let nsImage = NSImage(data: data) else {
            throw LakeshotError.exportFailed(reason: "Could not encode image for Universal Clipboard.")
        }
        let pasteboard = targetPasteboard
        pasteboard.clearContents()
        guard pasteboard.writeObjects([nsImage]) else {
            throw LakeshotError.exportFailed(reason: "Clipboard write failed.")
        }
    }

    public func copyPlainTextToClipboard(_ text: String) {
        let pasteboard = targetPasteboard
        pasteboard.clearContents()
        pasteboard.declareTypes([.string], owner: nil)
        pasteboard.setString(text, forType: .string)
    }

    public func saveArtifact(
        _ artifact: CapturedArtifact,
        format: ImageExportFormat,
        directoryURL: URL
    ) throws -> URL {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let destinationURL = uniqueFileURL(
            baseName: artifact.suggestedFilename,
            fileExtension: format.fileExtension,
            in: directoryURL
        )
        let encoded = try encodeImage(artifact.image, format: format, scaleFactor: artifact.scaleFactor)
        try encoded.write(to: destinationURL, options: .atomic)
        return destinationURL
    }

    public func writeTemporaryDragFile(
        _ artifact: CapturedArtifact,
        format: ImageExportFormat
    ) throws -> URL {
        let dragFolder = Self.temporaryDragBufferURL
        try FileManager.default.createDirectory(at: dragFolder, withIntermediateDirectories: true)
        let fileURL = dragFolder
            .appendingPathComponent(artifact.suggestedFilename)
            .appendingPathExtension(format.fileExtension)
        let encoded = try encodeImage(artifact.image, format: format, scaleFactor: artifact.scaleFactor)
        try encoded.write(to: fileURL, options: .atomic)
        return fileURL
    }

    public func recognizeTextOffline(in image: CGImage) async throws -> String {
        let blocks = try await recognizeTextBlocksOffline(in: image)
        return blocks.map(\.text).joined(separator: "\n")
    }

    public func recognizeTextBlocksOffline(in image: CGImage) async throws -> [OCRTextBlock] {
        // Accurate keeps accents, spaces, symbols and web addresses. Fast covers for it when it is late or fails.
        // Never run both at once: a stalled accurate pass would hold the fast one back too.
        let quick = try await Self.recognizeBlocks(in: image, level: .fast)
        let limit: Duration = Self.isTextRecognitionPrepared ? .seconds(8) : .milliseconds(1500)
        let accurate = try? await withDeadline(limit) { try await Self.recognizeBlocks(in: image, level: .accurate) }
        try Task.checkCancellation()
        guard let accurate, !accurate.isEmpty else { return quick }
        return accurate
    }

    private static let preparedVersionKey = "lakeshot.textRecognition.preparedVersion"

    /// Changes with every installed build and macOS version.
    private static var recognitionVersion: String {
        let values = try? Bundle.main.executableURL?.resourceValues(forKeys: [.contentModificationDateKey])
        let installed = Int(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)
        return "\(installed) \(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    private static var isTextRecognitionPrepared: Bool {
        UserDefaults.standard.string(forKey: preparedVersionKey) == recognitionVersion
    }

    /// macOS needs about half a minute the first time each installed version of an app reads text accurately.
    /// Doing it in the background after an install or update keeps that wait away from the user.
    public static func prepareTextRecognition() async {
        guard !isTextRecognitionPrepared, let sample = sampleTextImage() else { return }
        guard (try? await recognizeBlocks(in: sample, level: .accurate)) != nil else { return }
        UserDefaults.standard.set(recognitionVersion, forKey: preparedVersionKey)
    }

    private static func sampleTextImage() -> CGImage? {
        guard let context = CGContext(
            data: nil, width: 320, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 64))
        context.textPosition = CGPoint(x: 16, y: 22)
        let text = NSAttributedString(string: "Lakeshot 2048", attributes: [.font: NSFont.systemFont(ofSize: 28)])
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        return context.makeImage()
    }

    /// Top to bottom, then left to right among blocks that share a row.
    static func readingOrder(_ blocks: [OCRTextBlock]) -> [OCRTextBlock] {
        var rows: [[OCRTextBlock]] = []
        for block in blocks.sorted(by: { $0.normalizedRect.midY < $1.normalizedRect.midY }) {
            if let first = rows.last?.first,
               block.normalizedRect.midY - first.normalizedRect.midY < min(block.normalizedRect.height, first.normalizedRect.height) / 2 {
                rows[rows.count - 1].append(block)
            } else {
                rows.append([block])
            }
        }
        return rows.flatMap { $0.sorted { $0.normalizedRect.minX < $1.normalizedRect.minX } }
    }

    static func recognizeBlocks(
        in image: CGImage, level: VNRequestTextRecognitionLevel
    ) async throws -> [OCRTextBlock] {
        try await Task.detached(priority: .userInitiated) {
            let lines = try TextRecognizer.lines(in: image) { request in
                request.recognitionLevel = level
                request.usesLanguageCorrection = true
                request.automaticallyDetectsLanguage = false
                request.recognitionLanguages = ["es-ES", "en-US"]
            }
            let size = CGSize(width: image.width, height: image.height)
            let blocks: [OCRTextBlock] = lines.compactMap { line in
                guard !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return OCRTextBlock(
                    text: line.text,
                    normalizedRect: CGRect(
                        x: line.rect.minX / size.width, y: line.rect.minY / size.height,
                        width: line.rect.width / size.width, height: line.rect.height / size.height
                    ),
                    confidence: line.confidence
                )
            }

            return readingOrder(blocks)
        }.value
    }

    /// `scaleFactor` is stored as DPI, so a Retina capture opens and pastes at the size it had on screen.
    public func encodeImage(_ cgImage: CGImage, format: ImageExportFormat, scaleFactor: CGFloat = 1) throws -> Data {
        let utType: UTType = switch format {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        }

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            utType.identifier as CFString,
            1,
            nil
        ) else {
            throw LakeshotError.exportFailed(reason: "Failed to initialize ImageIO hardware encoder.")
        }

        let dpi = 72 * max(1, scaleFactor)
        var properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        if format == .jpeg || format == .heic {
            properties[kCGImageDestinationLossyCompressionQuality] = 0.92
        }

        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw LakeshotError.exportFailed(reason: "ImageIO failed to finalize encoded image.")
        }

        return mutableData as Data
    }

    private func uniqueFileURL(baseName: String, fileExtension: String, in directory: URL) -> URL {
        var candidate = directory.appendingPathComponent(baseName).appendingPathExtension(fileExtension)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory
                .appendingPathComponent("\(baseName) (\(counter))")
                .appendingPathExtension(fileExtension)
            counter += 1
        }
        return candidate
    }
}
