@preconcurrency import AVFoundation
import CoreDomain
import Foundation

/// Folds every audio track of a finished recording (system audio + microphone) into one AAC track,
/// so the file plays with all its sound in players that only read the first audio track
/// (browsers, Windows, most mobile apps). Video is copied without re-encoding.
enum AudioTrackMixdown {
    /// Rewrites `url` in place. Does nothing when the file has fewer than two audio tracks.
    /// If anything fails the original file is left untouched and the error is thrown.
    static func mixToSingleTrack(fileAt url: URL) async throws {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard audioTracks.count > 1 else { return }
        let videoTracks = try await asset.loadTracks(withMediaType: .video)

        let fileType: AVFileType = url.pathExtension.lowercased() == "mp4" ? .mp4 : .mov
        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".lakeshot-mix-\(UUID().uuidString)")
            .appendingPathExtension(url.pathExtension)

        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: tempURL, fileType: fileType)
        writer.shouldOptimizeForNetworkUse = (fileType == .mp4)

        var pumps: [TrackPump] = []

        for track in videoTracks {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                throw LakeshotError.encodingFailed(reason: "Cannot read video for audio mixing.")
            }
            reader.add(output)

            let formatHint = try await track.load(.formatDescriptions).first
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: formatHint)
            input.expectsMediaDataInRealTime = false
            input.transform = try await track.load(.preferredTransform)
            guard writer.canAdd(input) else {
                throw LakeshotError.encodingFailed(reason: "Could not copy the video track while mixing audio.")
            }
            writer.add(input)
            pumps.append(TrackPump(output: output, input: input))
        }

        let pcmSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let mixOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: pcmSettings)
        mixOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(mixOutput) else {
            throw LakeshotError.encodingFailed(reason: "Could not read the audio tracks for mixing.")
        }
        reader.add(mixOutput)

        let aacSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
        audioInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(audioInput) else {
            throw LakeshotError.encodingFailed(reason: "Could not create the mixed audio track.")
        }
        writer.add(audioInput)
        pumps.append(TrackPump(output: mixOutput, input: audioInput))

        guard reader.startReading() else {
            throw reader.error ?? LakeshotError.encodingFailed(reason: "Could not read the recording for audio mixing.")
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw writer.error ?? LakeshotError.encodingFailed(reason: "Could not write the mixed recording.")
        }
        writer.startSession(atSourceTime: .zero)

        let job = MixdownJob(reader: reader, writer: writer, pumps: pumps)
        await job.run()

        if reader.status != .completed || pumps.contains(where: { $0.appendFailed }) || writer.status != .completed {
            try? FileManager.default.removeItem(at: tempURL)
            throw reader.error ?? writer.error
                ?? LakeshotError.encodingFailed(reason: "Audio mixing did not complete.")
        }

        _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
    }
}

/// One reader output feeding one writer input. Only touched from the mixdown queue once started.
private final class TrackPump: @unchecked Sendable {
    let output: AVAssetReaderOutput
    let input: AVAssetWriterInput
    private var finished = false
    private(set) var appendFailed = false

    init(output: AVAssetReaderOutput, input: AVAssetWriterInput) {
        self.output = output
        self.input = input
    }

    /// Moves samples while the input accepts them. Returns true exactly once, when the track is done.
    func drain(reader: AVAssetReader) -> Bool {
        guard !finished else { return false }
        while input.isReadyForMoreMediaData {
            guard reader.status == .reading, let sample = output.copyNextSampleBuffer() else {
                finished = true
                break
            }
            if !input.append(sample) {
                appendFailed = true
                reader.cancelReading()
                finished = true
                break
            }
        }
        if finished {
            input.markAsFinished()
        }
        return finished
    }
}

/// Drives all reader → writer pumps on one serial queue and resumes once every track is drained.
private final class MixdownJob: @unchecked Sendable {
    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let pumps: [TrackPump]
    private let queue = DispatchQueue(label: "com.mainlake.lakeshot.audio.mixdown", qos: .userInitiated)

    init(reader: AVAssetReader, writer: AVAssetWriter, pumps: [TrackPump]) {
        self.reader = reader
        self.writer = writer
        self.pumps = pumps
    }

    func run() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            for pump in pumps {
                group.enter()
                pump.input.requestMediaDataWhenReady(on: queue) {
                    if pump.drain(reader: self.reader) {
                        group.leave()
                    }
                }
            }
            group.notify(queue: queue) {
                self.writer.finishWriting {
                    continuation.resume()
                }
            }
        }
    }
}
