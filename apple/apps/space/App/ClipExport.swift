import AVFoundation
import UIKit

struct ClipSource: Equatable {
    let file: URL
    let duration: Double
    let size: CGSize
    // Editing counts from the first frame, which need not be at zero in the file.
    let origin: CMTime
    let hasSound: Bool
}

extension ClipSource {
    init(_ file: URL) async throws {
        guard let track = try await AVURLAsset(url: file).loadTracks(withMediaType: .video).first
        else { throw ClipError.failed }
        let (range, natural, transform) = try await track.load(
            .timeRange, .naturalSize, .preferredTransform)
        self.file = file
        duration = range.duration.seconds
        size = CGRect(origin: .zero, size: natural).applying(transform).standardized.size
        origin = range.start
        hasSound = await SpaceVideos.hasSound(file)
        guard duration.isFinite, duration > 0, size.width > 0, size.height > 0 else {
            throw ClipError.failed
        }
    }

    func time(_ seconds: Double) -> CMTime {
        origin + CMTime(seconds: seconds, preferredTimescale: 90_000)
    }

    // Whole frames, so the first one is as long as the rest.
    func range(of edit: ClipEdit) -> CMTimeRange {
        let frames = max(1, (edit.length * 30 + 0.001).rounded(.down))
        return CMTimeRange(
            start: origin + CMTime(value: Int64((edit.start * 30).rounded()), timescale: 30),
            duration: CMTime(value: Int64(frames), timescale: 30))
    }

    func still(at seconds: Double) async throws -> SpaceUpload {
        try await SpaceUpload(frameOf: file, at: time(seconds), edge: 960)
    }

    // A frame of the editor's film strip only has to be near its place.
    func frame(at seconds: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        return try await generator.image(at: time(seconds)).image
    }
}

struct SpaceClip: Equatable {
    let file: URL
    let milliseconds: UInt32
}

enum ClipExport {
    static func cover(
        _ source: ClipSource, _ edit: ClipEdit, of clip: SpaceClip
    ) async throws -> SpaceUpload {
        let range = source.range(of: edit)
        let last = range.duration - CMTime(value: 1, timescale: 60)
        let time = min(max(source.time(edit.cover) - range.start, .zero), last)
        var cover = try await SpaceUpload(frameOf: clip.file, at: time)
        cover.clip = clip
        return cover
    }

    static func run(
        _ source: ClipSource, _ edit: ClipEdit, to file: URL,
        progress: @MainActor @Sendable (Double) -> Void
    ) async throws -> SpaceClip {
        do {
            try await write(source, edit, to: file, progress: progress)
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            try ClipRules.check(bytes: size)
            let duration = try await AVURLAsset(url: file).load(.duration)
            guard let milliseconds = ClipRules.milliseconds(duration) else {
                throw ClipError.failed
            }
            return SpaceClip(file: file, milliseconds: milliseconds)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private static func write(
        _ source: ClipSource, _ edit: ClipEdit, to file: URL,
        progress: @MainActor @Sendable (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: source.file)
        let range = source.range(of: edit)
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        var feeds = [try await picture(of: asset, source, in: range)]
        if !edit.isMuted, let sound = try await sound(of: asset) { feeds.append(sound) }
        for feed in feeds {
            guard reader.canAdd(feed.output), writer.canAdd(feed.input) else {
                throw ClipError.failed
            }
            reader.add(feed.output)
            writer.add(feed.input)
        }
        guard reader.startReading(), writer.startWriting() else { throw ClipError.failed }
        writer.startSession(atSourceTime: range.start)

        do {
            while !feeds.isEmpty {
                try Task.checkCancellation()
                var isIdle = true
                for (index, feed) in feeds.enumerated().reversed()
                where feed.input.isReadyForMoreMediaData {
                    isIdle = false
                    guard let sample = feed.output.copyNextSampleBuffer() else {
                        feed.input.markAsFinished()
                        feeds.remove(at: index)
                        continue
                    }
                    guard feed.input.append(sample) else { throw ClipError.failed }
                    if feed.input.mediaType == .video {
                        let done = sample.presentationTimeStamp - range.start
                        await progress(done.seconds / range.duration.seconds)
                    }
                }
                if isIdle { try await Task.sleep(for: .milliseconds(5)) }
            }
            guard reader.status == .completed else { throw ClipError.failed }
        } catch {
            reader.cancelReading()
            writer.cancelWriting()
            throw error
        }
        writer.endSession(atSourceTime: range.end)
        await writer.finishWriting()
        guard writer.status == .completed else { throw ClipError.failed }
    }

    private struct Feed {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
    }

    private static func picture(
        of asset: AVAsset, _ source: ClipSource, in range: CMTimeRange
    ) async throws -> Feed {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ClipError.failed
        }
        let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
        let size = ClipRules.size(for: source.size)
        let upright = CGRect(origin: .zero, size: natural).applying(transform).standardized

        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        let placed =
            transform
            .concatenating(.init(translationX: -upright.minX, y: -upright.minY))
            .concatenating(
                .init(scaleX: size.width / upright.width, y: size.height / upright.height))
        // A source slower than `frameDuration` keeps its own rate unless something moves, so this
        // moves by a thousandth of a pixel.
        layer.setTransformRamp(
            fromStart: placed, toEnd: placed.translatedBy(x: 0.001, y: 0), timeRange: range)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = range
        instruction.layerInstructions = [layer]
        let composition = AVMutableVideoComposition()
        composition.instructions = [instruction]
        composition.renderSize = size
        composition.frameDuration = CMTime(value: 1, timescale: 30)
        // Naming the standard range here is what turns an HDR source into it.
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: [track],
            videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String:
                    kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ])
        output.videoComposition = composition
        output.alwaysCopiesSampleData = false
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: size.width,
                AVVideoHeightKey: size.height,
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 4_000_000,
                    AVVideoMaxKeyFrameIntervalKey: 60,
                    AVVideoExpectedSourceFrameRateKey: 30,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoAllowFrameReorderingKey: false,
                ],
            ])
        return Feed(output: output, input: input)
    }

    private static func sound(of asset: AVAsset) async throws -> Feed? {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
            let format = try await track.load(.formatDescriptions).first
        else { return nil }
        let isAAC = [.mpeg4AAC, .mpeg4AAC_HE, .mpeg4AAC_HE_V2].contains(format.mediaSubType)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: isAAC
                ? nil
                : [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 2,
                ])
        output.alwaysCopiesSampleData = false
        let input = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: isAAC
                ? nil
                : [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
                ],
            sourceFormatHint: isAAC ? format : nil)
        return Feed(output: output, input: input)
    }
}

extension SpaceUpload {
    // An edge of zero keeps the frame's own size.
    init(frameOf file: URL, at time: CMTime, edge: CGFloat = 0) async throws {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: edge, height: edge)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let frame = try await generator.image(at: time).image
        guard let upload = Self(frame) else { throw ClipError.failed }
        self = upload
    }

    init?(_ image: CGImage) {
        guard let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.82) else {
            return nil
        }
        self.init(jpeg: jpeg, width: image.width, height: image.height)
    }
}
