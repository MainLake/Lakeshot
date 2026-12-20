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
        let data = try encodeImage(artifact.image, format: .png)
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
        let encoded = try encodeImage(artifact.image, format: format)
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
        let encoded = try encodeImage(artifact.image, format: format)
        try encoded.write(to: fileURL, options: .atomic)
        return fileURL
    }

    public func recognizeTextOffline(in image: CGImage) async throws -> String {
        let blocks = try await recognizeTextBlocksOffline(in: image)
        return blocks.map(\.text).joined(separator: "\n")
    }

    public func recognizeTextBlocksOffline(in image: CGImage) async throws -> [OCRTextBlock] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            // Fast offline recognition with explicit EN/ES languages avoids macOS 60s language-asset XPC stalls
            // and completes in < 40ms locally!
            request.recognitionLevel = .fast
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = ["es-ES", "en-US"]

            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try handler.perform([request])

            let observations = request.results ?? []
            let blocks: [OCRTextBlock] = observations.compactMap { obs in
                guard let candidate = obs.topCandidates(1).first,
                      !candidate.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return nil
                }
                // Convert Vision bottom-left [0..1] bounding box into top-left [0..1] image space
                let box = obs.boundingBox
                let topLeftRect = CGRect(
                    x: box.origin.x,
                    y: 1.0 - (box.origin.y + box.size.height),
                    width: box.size.width,
                    height: box.size.height
                )
                return OCRTextBlock(
                    text: candidate.string,
                    normalizedRect: topLeftRect,
                    confidence: candidate.confidence
                )
            }

            // Sort naturally top-to-bottom, then left-to-right for reading order
            return blocks.sorted { a, b in
                let rowDiff = abs(a.normalizedRect.minY - b.normalizedRect.minY)
                if rowDiff > 0.025 {
                    return a.normalizedRect.minY < b.normalizedRect.minY
                }
                return a.normalizedRect.minX < b.normalizedRect.minX
            }
        }.value
    }

    public func encodeImage(_ cgImage: CGImage, format: ImageExportFormat) throws -> Data {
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

        var properties: [CFString: Any] = [:]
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
