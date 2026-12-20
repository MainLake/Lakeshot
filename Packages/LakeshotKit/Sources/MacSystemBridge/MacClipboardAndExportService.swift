import AppKit
import CoreDomain
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Native macOS clipboard, hardware ImageIO encoder (PNG/JPEG/HEIC), Drag & Drop file writer, and offline Neural Engine OCR.
public final class MacClipboardAndExportService: ClipboardAndExportServiceProtocol, Sendable {
    public init() {}

    public func copyImageToClipboard(_ artifact: CapturedArtifact) throws {
        let data = try encodeImage(artifact.image, format: .png)
        guard let nsImage = NSImage(data: data) else {
            throw LakeshotError.exportFailed(reason: "Could not encode image for Universal Clipboard.")
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([nsImage])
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
        let dragFolder = FileManager.default.temporaryDirectory.appendingPathComponent("LakeshotDragBuffer", isDirectory: true)
        try FileManager.default.createDirectory(at: dragFolder, withIntermediateDirectories: true)
        let fileURL = dragFolder
            .appendingPathComponent(artifact.suggestedFilename)
            .appendingPathExtension(format.fileExtension)
        let encoded = try encodeImage(artifact.image, format: format)
        try encoded.write(to: fileURL, options: .atomic)
        return fileURL
    }

    public func recognizeTextOffline(in image: CGImage) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true

            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try handler.perform([request])

            let lines = (request.results ?? []).compactMap { observation in
                observation.topCandidates(1).first?.string
            }
            return lines.joined(separator: "\n")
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
