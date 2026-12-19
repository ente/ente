import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

public final class SlideshowExportEngine: Sendable {
    public init() {}

    public func export(
        _ request: SlideshowExportRequest,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        try? FileManager.default.removeItem(at: request.outputURL)
        do {
            try Task.checkCancellation()
            let opening = try request.opening.map {
                try loadOpening($0.url, width: request.width, height: request.height)
            }
            let subtitle = try request.opening?.subtitleURL.map {
                try loadOpening($0, width: request.width, height: request.height)
            }
            let ending: SlideshowEndingSource?
            if let endingURL = request.endingURL {
                ending = try await SlideshowEndingSource.prepare(url: endingURL, request: request)
            } else {
                ending = nil
            }
            let timeline = try await SlideshowTimeline.prepare(request)
            let session = try VideoWriterSession(
                settings: VideoWriterSettings(
                    outputURL: request.outputURL,
                    width: request.width,
                    height: request.height,
                    frameRate: request.frameRate,
                    bitrate: request.videoBitrate,
                    audio: timeline.hasAudio
                        ? VideoWriterAudioSettings(
                            sampleRate: SlideshowAudioProducer.sampleRate,
                            channelCount: SlideshowAudioProducer.channelCount
                        )
                        : nil
                ),
                onProgress: onProgress
            )
            try await session.run(
                frames: {
                    SlideshowFrameProducer(
                        request: request, timeline: timeline, pool: $0, opening: opening,
                        subtitle: subtitle, ending: ending)
                },
                audio: {
                    try SlideshowAudioProducer(
                        timeline: timeline,
                        endingDuration: Double(ending?.frameCount ?? 0) / Double(request.frameRate)
                    )
                }
            )
            let outputSize =
                (try? request.outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard outputSize > 0 else {
                throw VideoEditorError.export("Slideshow export produced no output")
            }
            onProgress(1)
            return request.outputURL
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: request.outputURL)
            throw CancellationError()
        } catch let error as VideoEditorError {
            try? FileManager.default.removeItem(at: request.outputURL)
            throw error
        } catch {
            try? FileManager.default.removeItem(at: request.outputURL)
            throw VideoEditorError.export("Failed to export slideshow", error)
        }
    }

    public func renderPhotoEnd(
        _ item: SlideshowItem,
        outputURL: URL,
        width: Int,
        height: Int,
        frameRate: Int
    ) async throws {
        guard case .photo(let inputURL, let durationMs, let motion) = item,
            inputURL.isFileURL, outputURL.isFileURL,
            inputURL.standardizedFileURL.resolvingSymlinksInPath()
                != outputURL.standardizedFileURL.resolvingSymlinksInPath(),
            motion.backgroundURL != outputURL.standardizedFileURL.resolvingSymlinksInPath(),
            (try? inputURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
            durationMs > 0, width > 0, height > 0, width % 2 == 0, height % 2 == 0,
            (1...60).contains(frameRate)
        else {
            throw VideoEditorError.invalidRequest("Invalid slideshow photo ending request")
        }
        try Task.checkCancellation()
        let canvas = SlideshowCanvas(width: width, height: height, frameRate: frameRate)
        let duration = Double(durationMs) / 1_000
        let photo = try canvas.loadPhoto(inputURL, motion: motion, duration: duration)
        let png = try canvas.photoEndPNG(photo, duration: duration)
        try Task.checkCancellation()
        try png.write(to: outputURL, options: .atomic)
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: outputURL)
            throw CancellationError()
        }
    }

    private func loadOpening(_ url: URL, width: Int, height: Int) throws -> CIImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            CGImageSourceGetType(source) as String? == UTType.png.identifier,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
            properties[kCGImagePropertyPixelWidth] as? Int == width,
            properties[kCGImagePropertyPixelHeight] as? Int == height,
            let image = CGImageSourceCreateImageAtIndex(
                source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else {
            throw VideoEditorError.invalidRequest("Invalid slideshow opening image")
        }
        return CIImage(cgImage: image).applyingFilter("CILinearToSRGBToneCurve")
    }
}

struct SlideshowVideoSource: @unchecked Sendable {
    let asset: AVURLAsset
    let videoTrack: AVAssetTrack
    let audioTrack: AVAssetTrack?
    let orientation: CGImagePropertyOrientation
    let trackStart: CMTime
    var readRange: CMTimeRange?
}

struct SlideshowSegment: @unchecked Sendable {
    let item: SlideshowItem
    let start: Double
    let duration: Double
    let video: SlideshowVideoSource?

    var end: Double { start + duration }

    var playsVideoAudio: Bool {
        if case .video(_, let isMuted, _, _, _) = item, !isMuted, video?.audioTrack != nil {
            return true
        }
        return false
    }
}

struct SlideshowMusicSource: @unchecked Sendable {
    let asset: AVURLAsset
    let track: AVAssetTrack
    let fadeIn: Double
    let fadeOut: Double
    let duckedVolume: Double
    let duckFade: Double

    var videoAudioGain: Double { 1 / (1 + duckedVolume) }
    var duckedMusicGain: Double { duckedVolume * videoAudioGain }
}

struct SlideshowTimeline: Sendable {
    let segments: [SlideshowSegment]
    let music: SlideshowMusicSource?

    var duration: Double { segments.last?.end ?? 0 }

    var hasAudio: Bool {
        music != nil || segments.contains(where: \.playsVideoAudio)
    }

    static func prepare(_ request: SlideshowExportRequest) async throws -> SlideshowTimeline {
        var segments: [SlideshowSegment] = []
        var cursor: Double = 0
        for item in request.items {
            try Task.checkCancellation()
            switch item {
            case .photo(_, let durationMs, _):
                let duration = Double(durationMs) / 1000
                segments.append(
                    SlideshowSegment(item: item, start: cursor, duration: duration, video: nil))
                cursor += duration
            case .video(let url, _, let maxDurationMs, _, _):
                var source = try await loadVideo(url)
                var duration = try await source.asset.load(.duration).seconds
                guard duration.isFinite, duration > 0 else {
                    throw VideoEditorError.composition("Slideshow video has no duration")
                }
                if let maxDurationMs, Double(maxDurationMs) / 1000 < duration {
                    duration = Double(maxDurationMs) / 1000
                    source.readRange = CMTimeRange(
                        start: source.trackStart,
                        duration: CMTime(seconds: duration, preferredTimescale: 600)
                    )
                }
                segments.append(
                    SlideshowSegment(item: item, start: cursor, duration: duration, video: source)
                )
                cursor += duration
            }
        }
        var music: SlideshowMusicSource?
        if let requestedMusic = request.music {
            let asset = AVURLAsset(url: requestedMusic.url)
            if let track = try await asset.loadTracks(withMediaType: .audio).first {
                music = SlideshowMusicSource(
                    asset: asset,
                    track: track,
                    fadeIn: Double(requestedMusic.fadeInMs) / 1000,
                    fadeOut: Double(requestedMusic.fadeOutMs) / 1000,
                    duckedVolume: requestedMusic.duckedVolume,
                    duckFade: Double(requestedMusic.duckFadeMs) / 1000
                )
            }
        }
        return SlideshowTimeline(segments: segments, music: music)
    }

    private static func loadVideo(_ url: URL) async throws -> SlideshowVideoSource {
        let asset = AVURLAsset(url: url)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoEditorError.composition("Slideshow video has no video track")
        }
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        let transform = try await videoTrack.load(.preferredTransform)
        let timeRange = try await videoTrack.load(.timeRange)
        return SlideshowVideoSource(
            asset: asset,
            videoTrack: videoTrack,
            audioTrack: audioTrack,
            orientation: orientation(for: transform),
            trackStart: timeRange.start
        )
    }

    private static func orientation(for transform: CGAffineTransform) -> CGImagePropertyOrientation {
        let mirrored = transform.a * transform.d - transform.b * transform.c < 0
        if transform.a == 0 && transform.d == 0 {
            if transform.b > 0 { return mirrored ? .leftMirrored : .right }
            if transform.b < 0 { return mirrored ? .rightMirrored : .left }
            return .up
        }
        if transform.a < 0 { return mirrored ? .upMirrored : .down }
        return mirrored ? .downMirrored : .up
    }
}

private func smoothstep(_ value: Double) -> Double {
    let t = min(max(value, 0), 1)
    return t * t * (3 - 2 * t)
}

private func bezierEase(_ value: Double, _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> Double {
    guard value > 0, value < 1 else { return min(max(value, 0), 1) }
    func point(_ a: Double, _ b: Double, _ t: Double) -> Double {
        let inverse = 1 - t
        return 3 * a * inverse * inverse * t + 3 * b * inverse * t * t + t * t * t
    }
    var low = 0.0
    var high = 1.0
    for _ in 0..<15 {
        let t = (low + high) / 2
        if point(x1, x2, t) < value { low = t } else { high = t }
    }
    return point(y1, y2, (low + high) / 2)
}

private final class SlideshowEndingSource: @unchecked Sendable {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let width: Int
    private let height: Int
    private let encodedFrameCount: Int
    private var consumedFrames = 0

    var frameCount: Int { encodedFrameCount + 1 }

    static func prepare(url: URL, request: SlideshowExportRequest) async throws -> SlideshowEndingSource {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        guard tracks.count == 1, audio.isEmpty, let track = tracks.first,
            try await track.load(.naturalSize) == CGSize(width: request.width, height: request.height),
            try await track.load(.preferredTransform).isIdentity,
            abs(try await track.load(.nominalFrameRate) - Float(request.frameRate)) < 0.01
        else {
            throw VideoEditorError.invalidRequest("Invalid slideshow ending track")
        }
        let duration = try await track.load(.timeRange).duration.seconds
        guard let encodedFrameCount = Int(exactly: (duration * Double(request.frameRate)).rounded()),
            encodedFrameCount > 0, encodedFrameCount < Int.max
        else {
            throw VideoEditorError.invalidRequest("Invalid slideshow ending duration")
        }
        return try SlideshowEndingSource(
            asset: asset, track: track, width: request.width, height: request.height,
            encodedFrameCount: encodedFrameCount
        )
    }

    private init(
        asset: AVAsset, track: AVAssetTrack, width: Int, height: Int, encodedFrameCount: Int
    ) throws {
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
        )
        self.width = width
        self.height = height
        self.encodedFrameCount = encodedFrameCount
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw VideoEditorError.composition("Cannot read slideshow ending frames")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw VideoEditorError.composition("Failed to read slideshow ending frames", reader.error)
        }
    }

    func next() throws -> CVPixelBuffer? {
        if consumedFrames == encodedFrameCount {
            guard output.copyNextSampleBuffer() == nil, reader.status == .completed else {
                throw VideoEditorError.composition("Unexpected slideshow ending frame count", reader.error)
            }
            return nil
        }
        guard let sample = output.copyNextSampleBuffer(),
            let buffer = CMSampleBufferGetImageBuffer(sample),
            CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height
        else {
            throw VideoEditorError.composition("Invalid slideshow ending frame", reader.error)
        }
        consumedFrames += 1
        return buffer
    }
}

private final class SlideshowFrameProducer: VideoWriterFrameSource, @unchecked Sendable {
    typealias Frame = VideoWriterFrame

    private struct VideoState {
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
        var background: CIImage?
        var lastImage: CIImage?
        var lastFrameIndex: Int64 = -1
    }

    private static let timescale: CMTimeScale = 1_000_000
    private let request: SlideshowExportRequest
    private let segments: [SlideshowSegment]
    private let pool: CVPixelBufferPool
    private let canvas: SlideshowCanvas
    private var frameRect: CGRect { canvas.frameRect }
    private var needsTransitionFrame: Bool { crossfade > 0 && segmentIndex + 1 < segments.count }
    private let crossfade: Double
    private let frameInterval: Double
    private let estimatedFrames: Double
    private let ending: SlideshowEndingSource?
    private var finalPhotoFrame: Frame?
    private var endingFrameIndex: Int64 = 0
    private var segmentIndex = 0
    private var hold: CIImage
    private var opening: CIImage?
    private var subtitle: CIImage?
    private var photo: SlideshowCanvas.PhotoState?
    private var video: VideoState?
    private var framesWritten = 0
    private var reportedProgress = 0.0
    private var lastTime = CMTime.invalid

    init(
        request: SlideshowExportRequest,
        timeline: SlideshowTimeline,
        pool: CVPixelBufferPool,
        opening: CIImage?,
        subtitle: CIImage?,
        ending: SlideshowEndingSource?
    ) {
        self.request = request
        segments = timeline.segments
        self.pool = pool
        canvas = SlideshowCanvas(width: request.width, height: request.height, frameRate: request.frameRate)
        crossfade = Double(request.crossfadeMs) / 1000
        frameInterval = 1 / Double(request.frameRate)
        estimatedFrames =
            max(1, timeline.duration * Double(request.frameRate))
            + Double(ending?.frameCount ?? 0)
        hold = CIImage(color: .black).cropped(to: canvas.frameRect)
        self.opening = opening
        self.subtitle = subtitle
        self.ending = ending
    }

    func takeProgressUpdate() -> Double? {
        let progress = min(1, Double(framesWritten) / estimatedFrames)
        guard progress - reportedProgress >= 0.01 else { return nil }
        reportedProgress = progress
        return progress
    }

    func next() throws -> Frame? {
        while segmentIndex < segments.count {
            let segment = segments[segmentIndex]
            let frame: Frame?
            switch segment.item {
            case .photo:
                frame = try nextPhotoFrame(segment)
            case .video:
                frame = try nextVideoFrame(segment)
            }
            if let frame {
                framesWritten += 1
                lastTime = frame.time
                return frame
            }
            segmentIndex += 1
        }
        return try nextEndingFrame()
    }

    private func nextEndingFrame() throws -> Frame? {
        guard let ending else { return nil }
        guard let finalPhotoFrame else {
            throw VideoEditorError.composition("Slideshow ending requires a final photo frame")
        }
        let buffer = endingFrameIndex == 0 ? finalPhotoFrame.buffer : try ending.next()
        guard let buffer else { return nil }
        endingFrameIndex += 1
        framesWritten += 1
        let delay = CMTime(value: endingFrameIndex, timescale: CMTimeScale(request.frameRate))
        return Frame(buffer: buffer, time: CMTimeAdd(finalPhotoFrame.time, delay))
    }

    private func nextPhotoFrame(_ segment: SlideshowSegment) throws -> Frame? {
        guard case .photo(let url, _, let motion) = segment.item else { return nil }
        if photo == nil {
            photo = try canvas.loadPhoto(url, motion: motion, duration: segment.duration)
        }
        guard var state = photo, state.frameIndex < state.frameCount else {
            photo = nil
            return nil
        }
        let elapsed = Double(state.frameIndex) * frameInterval
        let composite = canvas.photoFrame(state, elapsed: elapsed, duration: segment.duration)
        let image = withOpening(
            dissolved(composite, elapsed: elapsed), elapsed: segment.start + elapsed)
        let frame = Frame(buffer: try render(image), time: time(segment.start + elapsed))
        state.frameIndex += 1
        if state.frameIndex == state.frameCount {
            if ending != nil, segmentIndex == segments.count - 1 {
                guard opening == nil, segmentIndex == 0 || elapsed >= crossfade else {
                    throw VideoEditorError.invalidRequest(
                        "The final slideshow photo must finish transitioning before the ending")
                }
                finalPhotoFrame = frame
            } else if needsTransitionFrame {
                hold = try canvas.renderHold(composite)
            }
        }
        photo = state
        return frame
    }

    private func nextVideoFrame(_ segment: SlideshowSegment) throws -> Frame? {
        guard let source = segment.video,
            case .video(_, _, _, let viewport, let videoScale) = segment.item
        else { return nil }
        if video == nil {
            let reader = try AVAssetReader(asset: source.asset)
            let output = AVAssetReaderTrackOutput(
                track: source.videoTrack,
                outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ]
            )
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                throw VideoEditorError.composition("Cannot read slideshow video frames")
            }
            reader.add(output)
            if let readRange = source.readRange {
                reader.timeRange = readRange
            }
            guard reader.startReading() else {
                throw VideoEditorError.composition(
                    "Failed to read slideshow video", reader.error)
            }
            video = VideoState(reader: reader, output: output)
        }
        guard var state = video else { return nil }
        while let sample = state.output.copyNextSampleBuffer() {
            guard let imageBuffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let elapsedTime = CMTimeSubtract(
                CMSampleBufferGetPresentationTimeStamp(sample), source.trackStart
            )
            let elapsed = elapsedTime.seconds
            guard elapsed >= 0, elapsed < segment.duration else { continue }
            let halfTick = 0.5 / Double(elapsedTime.timescale)
            let frameIndex = Int64((elapsed + halfTick) * Double(request.frameRate))
            guard frameIndex > state.lastFrameIndex else { continue }
            let frameTime = time(segment.start + elapsed)
            guard !lastTime.isValid || CMTimeCompare(frameTime, lastTime) > 0 else { continue }
            var frame = CIImage(cvPixelBuffer: imageBuffer)
            if viewport != nil {
                let display = CVImageBufferGetDisplaySize(imageBuffer)
                let clean = CVImageBufferGetCleanRect(imageBuffer)
                if !clean.isEmpty, display.width > 0, display.height > 0,
                    clean != frame.extent || display != frame.extent.size
                {
                    let transform = CGAffineTransform(
                        scaleX: display.width / clean.width, y: display.height / clean.height
                    ).translatedBy(x: -clean.minX, y: -clean.minY)
                    frame = frame.cropped(to: clean).transformed(by: transform)
                }
            }
            frame = frame.oriented(source.orientation)
            let background = try state.background ?? ((viewport == nil && videoScale == nil)
                ? videoBackground(for: frame)
                : CIImage(color: .black).cropped(to: frameRect))
            state.background = background
            let image = canvas.fitted(frame, scale: videoScale ?? 1, offset: .zero, viewport: canvas.frameViewport(viewport))
                .composited(over: background)
            let composite = withOpening(
                dissolved(image, elapsed: elapsed), elapsed: segment.start + elapsed)
            let buffer = try render(composite)
            if needsTransitionFrame { state.lastImage = image }
            state.lastFrameIndex = frameIndex
            video = state
            return Frame(buffer: buffer, time: frameTime)
        }
        if state.reader.status == .failed {
            throw VideoEditorError.composition("Failed to decode slideshow video", state.reader.error)
        }
        if let lastImage = state.lastImage {
            hold = try canvas.renderHold(lastImage)
        }
        video = nil
        return nil
    }

    private func dissolved(_ image: CIImage, elapsed: Double) -> CIImage {
        guard segmentIndex > 0, crossfade > 0, elapsed < crossfade else { return image }
        guard elapsed > 0 else { return hold }
        let progress = elapsed / crossfade
        let viewerDissolve = segments[segmentIndex].item.viewport != nil
        let amount = viewerDissolve ? bezierEase(progress, 0, 0, 0.58, 1) : smoothstep(progress)
        if !viewerDissolve, case .video = segments[segmentIndex].item {
            return hold.applyingFilter(
                "CIDissolveTransition",
                parameters: [
                    kCIInputTargetImageKey: image,
                    kCIInputTimeKey: amount,
                ]
            )
        }
        let outgoingAlpha = viewerDissolve ? min(1, 2 * (1 - progress)) : 1
        let previous = hold.applyingFilter("CILinearToSRGBToneCurve")
        let outgoing = outgoingAlpha < 1
            ? previous.applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": CIVector(x: outgoingAlpha, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: outgoingAlpha, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: outgoingAlpha, w: 0),
                ]
            ) : previous
        let mask = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: amount))
            .cropped(to: frameRect)
        return image.applyingFilter("CILinearToSRGBToneCurve").applyingFilter(
            "CIBlendWithAlphaMask",
            parameters: [
                kCIInputBackgroundImageKey: outgoing,
                kCIInputMaskImageKey: mask,
            ]
        ).applyingFilter("CISRGBToneCurveToLinear")
    }

    private func withOpening(_ image: CIImage, elapsed: Double) -> CIImage {
        guard let opening, let settings = request.opening else { return image }
        let fadeElapsed = elapsed * 1_000 - Double(settings.holdMs)
        let fadeDuration = Double(settings.fadeMs)
        guard fadeElapsed < fadeDuration else {
            self.opening = nil
            subtitle = nil
            return image
        }
        func layer(_ image: CIImage, samples: [Double]) -> CIImage {
            let alpha: Double
            if samples.isEmpty {
                alpha = 1 - smoothstep(fadeElapsed / fadeDuration)
            } else {
                let frame = min(elapsed * Double(request.frameRate), Double(samples.count - 1))
                let index = Int(frame)
                alpha = samples[index] +
                    (samples[min(index + 1, samples.count - 1)] - samples[index]) * (frame - Double(index))
            }
            let arrival = fadeElapsed < 0 ? alpha : (samples.max() ?? 1)
            let offset = settings.arrivalOffsetY * (1 - arrival) * frameRect.height
            if alpha == 1, offset == 0 { return image }
            let faded = image.applyingFilter(
                "CIColorMatrix",
                parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)]
            )
            return offset == 0 ? faded : faded.transformed(by: CGAffineTransform(translationX: 0, y: -offset))
        }

        let title = layer(opening, samples: settings.titleOpacity)
        let background = image.applyingFilter("CILinearToSRGBToneCurve")
        let composed = title.composited(over: background)
        return (subtitle.map { layer($0, samples: settings.subtitleOpacity).composited(over: composed) } ?? composed)
            .applyingFilter("CISRGBToneCurveToLinear")
    }

    private func videoBackground(for frame: CIImage) throws -> CIImage {
        let extent = frame.extent
        let scale = canvas.containScale(for: extent)
        guard
            frameRect.width - extent.width * scale >= 1
                || frameRect.height - extent.height * scale >= 1
        else { return CIImage(color: .black).cropped(to: frameRect) }
        return try canvas.renderHold(
            canvas.blurredBackground(shrunk(frame, to: SlideshowCanvas.backgroundSampleSize)))
    }

    private func shrunk(_ image: CIImage, to maxPixelSize: Int) -> CIImage {
        let longSide = max(image.extent.width, image.extent.height)
        guard longSide > CGFloat(maxPixelSize) else { return image }
        let scale = CGFloat(maxPixelSize) / longSide
        return image.clampedToExtent()
            .applyingFilter(
                "CILanczosScaleTransform",
                parameters: [
                    kCIInputScaleKey: scale,
                    kCIInputAspectRatioKey: 1,
                ]
            )
            .cropped(to: image.extent.applying(CGAffineTransform(scaleX: scale, y: scale)).integral)
    }

    private func render(_ image: CIImage) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        guard status == kCVReturnSuccess, let buffer else {
            throw VideoEditorError.export("Failed to allocate slideshow frame")
        }
        canvas.render(image, to: buffer)
        return buffer
    }

    private func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: Self.timescale)
    }
}

private struct SlideshowCanvas {
    static let backgroundSampleSize = 32

    struct PhotoState {
        let image: CIImage
        let background: CIImage
        let motion: SlideshowMotion
        let frameCount: Int
        var frameIndex = 0
    }

    let frameRect: CGRect
    private let frameRate: Int
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)

    init(width: Int, height: Int, frameRate: Int) {
        frameRect = CGRect(x: 0, y: 0, width: width, height: height)
        self.frameRate = frameRate
    }

    func loadPhoto(_ url: URL, motion: SlideshowMotion, duration: Double) throws -> PhotoState {
        let maxScale = max(motion.startScale, motion.endScale)
        guard let maxPixelSize = Int(exactly: (Double(max(frameRect.width, frameRect.height)) * maxScale).rounded(.up)),
            maxPixelSize > 0
        else {
            throw VideoEditorError.invalidRequest("Invalid slideshow photo size")
        }
        let viewport = motion.viewport.map { frameViewport($0) }
        let image = try loadImage(url, maxPixelSize: maxPixelSize, viewport: viewport, scale: maxScale)
        let background: CIImage
        if let backgroundURL = motion.backgroundURL {
            let raster = try loadImage(backgroundURL, maxPixelSize: Int(max(frameRect.width, frameRect.height)))
            background = try renderHold(raster.transformed(by: CGAffineTransform(
                scaleX: frameRect.width / raster.extent.width,
                y: frameRect.height / raster.extent.height
            )))
        } else if viewport != nil {
            background = CIImage(color: .black).cropped(to: frameRect)
        } else {
            background = try renderHold(
                blurredBackground(try loadImage(url, maxPixelSize: Self.backgroundSampleSize)))
        }
        return PhotoState(
            image: image,
            background: background,
            motion: motion,
            frameCount: max(1, Int((duration * Double(frameRate)).rounded()))
        )
    }

    func photoFrame(_ state: PhotoState, elapsed: Double, duration: Double) -> CIImage {
        let time = (elapsed - Double(state.motion.holdMs) / 1_000) / duration
        let progress = state.motion.viewport != nil ? bezierEase(time, 0.42, 0, 0.58, 1) : smoothstep(time)
        let scale =
            state.motion.startScale
            + (state.motion.endScale - state.motion.startScale) * progress
        let offset = CGPoint(
            x: state.motion.startOffset.x
                + (state.motion.endOffset.x - state.motion.startOffset.x) * progress,
            y: state.motion.startOffset.y
                + (state.motion.endOffset.y - state.motion.startOffset.y) * progress
        )
        return fitted(state.image, scale: scale, offset: offset, viewport: frameViewport(state.motion.viewport))
            .composited(over: state.background)
    }

    func photoEndPNG(_ state: PhotoState, duration: Double) throws -> Data {
        guard let colorSpace else {
            throw VideoEditorError.export("Cannot create slideshow photo ending color space")
        }
        let elapsed = Double(state.frameCount - 1) * (1 / Double(frameRate))
        let buffer = try renderedBuffer(photoFrame(state, elapsed: elapsed, duration: duration))
        let image = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: colorSpace])
        guard let png = context.pngRepresentation(of: image, format: .RGBA8, colorSpace: colorSpace) else {
            throw VideoEditorError.frameWrite("Failed to render slideshow photo ending")
        }
        return png
    }

    func frameViewport(_ normalized: CGRect?) -> CGRect {
        guard let normalized else { return frameRect }
        return CGRect(
            x: normalized.minX * frameRect.width,
            y: (1 - normalized.maxY) * frameRect.height,
            width: normalized.width * frameRect.width,
            height: normalized.height * frameRect.height
        )
    }

    func fitted(_ image: CIImage, scale: Double, offset: CGPoint, viewport: CGRect) -> CIImage {
        let extent = image.extent
        let totalScale = min(viewport.width / extent.width, viewport.height / extent.height) * scale
        let transform = CGAffineTransform(
            translationX: viewport.midX + offset.x * viewport.width,
            y: viewport.midY - offset.y * viewport.height
        )
        .scaledBy(x: totalScale, y: totalScale)
        .translatedBy(x: -extent.midX, y: -extent.midY)
        return image.transformed(by: transform).cropped(to: viewport)
    }

    func containScale(for extent: CGRect) -> CGFloat {
        min(frameRect.width / extent.width, frameRect.height / extent.height)
    }

    func blurredBackground(_ sample: CIImage) -> CIImage {
        covered(sample)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 24)
            .cropped(to: frameRect)
    }

    private func covered(_ image: CIImage) -> CIImage {
        let extent = image.extent
        let coverScale = max(frameRect.width / extent.width, frameRect.height / extent.height)
        let transform = CGAffineTransform(translationX: frameRect.midX, y: frameRect.midY)
            .scaledBy(x: coverScale, y: coverScale)
            .translatedBy(x: -extent.midX, y: -extent.midY)
        return image.transformed(by: transform).cropped(to: frameRect)
    }

    private func loadImage(
        _ url: URL, maxPixelSize: Int, viewport: CGRect? = nil, scale: Double = 1
    ) throws -> CIImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw VideoEditorError.composition("Failed to decode slideshow photo")
        }
        var decodeSize = maxPixelSize
        if let viewport {
            decodeSize = min(decodeSize, 4096)
            if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let width = properties[kCGImagePropertyPixelWidth] as? Double, width > 0,
                let height = properties[kCGImagePropertyPixelHeight] as? Double, height > 0
            {
                let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
                let rotated = (5...8).contains(orientation)
                let fit = min(viewport.width / (rotated ? height : width), viewport.height / (rotated ? width : height))
                let longest = max(width, height)
                let budget = sqrt(4_000_000 * longest / min(width, height))
                decodeSize = max(1, Int(min(Double(decodeSize), min(fit * scale * longest, budget)).rounded(.up)))
            }
        }
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: decodeSize,
                ] as CFDictionary
            )
        else {
            throw VideoEditorError.composition("Failed to decode slideshow photo")
        }
        return CIImage(cgImage: cgImage)
    }

    func render(_ image: CIImage, to buffer: CVPixelBuffer) {
        context.render(image, to: buffer, bounds: frameRect, colorSpace: colorSpace)
    }

    func renderHold(_ image: CIImage) throws -> CIImage {
        CIImage(cvPixelBuffer: try renderedBuffer(image))
    }

    private func renderedBuffer(_ image: CIImage) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            Int(frameRect.width),
            Int(frameRect.height),
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            &buffer
        )
        guard status == kCVReturnSuccess, let buffer else {
            throw VideoEditorError.export("Failed to allocate slideshow transition frame")
        }
        render(image, to: buffer)
        return buffer
    }
}

private final class SlideshowAudioProducer: VideoWriterAudioSource, @unchecked Sendable {
    static let sampleRate = 44_100
    static let channelCount = 2
    private static let chunkFrames: Int64 = 1024

    private struct VideoAudio {
        let start: Int64
        let end: Int64
        let asset: AVAsset
        let track: AVAssetTrack
    }

    private let formatDescription: CMAudioFormatDescription
    private let totalFrames: Int64
    private let videoAudio: [VideoAudio]
    private let music: PcmSource?
    private let musicEnvelope: SlideshowMusicEnvelope?
    private let videoAudioGain: Float
    private var videoReader: PcmSource?
    private var videoReaderIndex: Int?
    private var position: Int64 = 0

    init(timeline: SlideshowTimeline, endingDuration: Double) throws {
        let sampleRate = Double(Self.sampleRate)
        let duration = timeline.duration + (timeline.music == nil ? 0 : endingDuration)
        guard let totalFrames = Int64(exactly: (duration * sampleRate).rounded()) else {
            throw VideoEditorError.invalidRequest("Invalid slideshow audio duration")
        }
        let audibleSegments = timeline.segments.filter(\.playsVideoAudio)
        let videoAudio: [VideoAudio] = audibleSegments.compactMap { segment in
            guard let video = segment.video, let track = video.audioTrack else { return nil }
            let start = Int64((segment.start * sampleRate).rounded())
            let end = Int64((segment.end * sampleRate).rounded())
            guard end > start else { return nil }
            return VideoAudio(start: start, end: end, asset: video.asset, track: track)
        }
        self.totalFrames = totalFrames
        self.videoAudio = videoAudio
        music = timeline.music.map { PcmSource(asset: $0.asset, track: $0.track) }
        videoAudioGain = Float(timeline.music?.videoAudioGain ?? 1)
        musicEnvelope = timeline.music.map { music in
            SlideshowMusicEnvelope(
                totalFrames: Double(totalFrames),
                fadeInFrames: music.fadeIn * sampleRate,
                fadeOutFrames: music.fadeOut * sampleRate,
                duckedMusicGain: music.duckedMusicGain,
                duckFadeFrames: music.duckFade * sampleRate,
                videoAudio: audibleSegments.map {
                    (start: $0.start * sampleRate, end: $0.end * sampleRate)
                }
            )
        }

        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(Self.channelCount * 2),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(Self.channelCount * 2),
            mChannelsPerFrame: UInt32(Self.channelCount),
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var formatDescription: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &description,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDescription
        )
        guard status == noErr, let formatDescription else {
            throw VideoEditorError.export("Failed to describe slideshow audio")
        }
        self.formatDescription = formatDescription
    }

    func next() throws -> CMSampleBuffer? {
        guard position < totalFrames else { return nil }
        let videoIndex = videoAudio.firstIndex { position >= $0.start && position < $0.end }
        var chunkEnd = min(position + Self.chunkFrames, totalFrames)
        if let videoIndex {
            chunkEnd = min(chunkEnd, videoAudio[videoIndex].end)
        } else if let upcoming = videoAudio.first(where: { $0.start > position }) {
            chunkEnd = min(chunkEnd, upcoming.start)
        }
        let frames = Int(chunkEnd - position)
        var samples = [Int16](repeating: 0, count: frames * Self.channelCount)
        if let music, let musicEnvelope {
            try music.read(into: &samples, frames: frames, loops: true)
            applyMusicGain(musicEnvelope, to: &samples, frames: frames)
        }
        if let videoIndex {
            try mixVideoAudio(videoIndex, into: &samples, frames: frames)
        } else {
            videoReader = nil
            videoReaderIndex = nil
        }
        let sample = try makeSampleBuffer(samples, frames: frames, at: position)
        position = chunkEnd
        return sample
    }

    private func mixVideoAudio(_ index: Int, into samples: inout [Int16], frames: Int) throws {
        if videoReaderIndex != index {
            let video = videoAudio[index]
            videoReader = PcmSource(asset: video.asset, track: video.track)
            videoReaderIndex = index
        }
        var video = [Int16](repeating: 0, count: samples.count)
        try videoReader?.read(into: &video, frames: frames, loops: false)
        for sample in samples.indices {
            let scaled = Int32((Float(video[sample]) * videoAudioGain).rounded())
            samples[sample] = Int16(clamping: Int32(samples[sample]) + scaled)
        }
    }

    private func applyMusicGain(
        _ envelope: SlideshowMusicEnvelope,
        to samples: inout [Int16],
        frames: Int
    ) {
        for frame in 0..<frames {
            let gain = envelope.gain(at: Double(position + Int64(frame)))
            guard gain < 1 else { continue }
            let clamped = Float(max(gain, 0))
            for channel in 0..<Self.channelCount {
                let index = frame * Self.channelCount + channel
                samples[index] = Int16((Float(samples[index]) * clamped).rounded())
            }
        }
    }

    private func makeSampleBuffer(
        _ samples: [Int16],
        frames: Int,
        at position: Int64
    ) throws -> CMSampleBuffer {
        let byteCount = samples.count * MemoryLayout<Int16>.size
        var blockBuffer: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == kCMBlockBufferNoErr, let blockBuffer else {
            throw VideoEditorError.export("Failed to allocate slideshow audio")
        }
        status = samples.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(
                with: bytes.baseAddress!,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard status == kCMBlockBufferNoErr else {
            throw VideoEditorError.export("Failed to copy slideshow audio")
        }
        var sampleBuffer: CMSampleBuffer?
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: frames,
            presentationTimeStamp: CMTime(value: position, timescale: CMTimeScale(Self.sampleRate)),
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer else {
            throw VideoEditorError.export("Failed to build slideshow audio")
        }
        return sampleBuffer
    }
}

private struct SlideshowMusicEnvelope {
    let totalFrames: Double
    let fadeInFrames: Double
    let fadeOutFrames: Double
    let duckedMusicGain: Double
    let duckFadeFrames: Double
    let ducks: [(start: Double, end: Double)]

    init(
        totalFrames: Double,
        fadeInFrames: Double,
        fadeOutFrames: Double,
        duckedMusicGain: Double,
        duckFadeFrames: Double,
        videoAudio: [(start: Double, end: Double)]
    ) {
        self.totalFrames = totalFrames
        self.fadeInFrames = fadeInFrames
        self.fadeOutFrames = fadeOutFrames
        self.duckedMusicGain = duckedMusicGain
        self.duckFadeFrames = duckFadeFrames
        var ducks: [(start: Double, end: Double)] = []
        for range in videoAudio {
            if let last = ducks.last, (range.start - last.end).rounded() <= 2 * duckFadeFrames {
                ducks[ducks.count - 1] = (last.start, range.end)
            } else {
                ducks.append(range)
            }
        }
        self.ducks = ducks
    }

    func gain(at frame: Double) -> Double {
        var gain = 1.0
        if fadeInFrames > 0 {
            gain = min(gain, frame / fadeInFrames)
        }
        if fadeOutFrames > 0 {
            gain = min(gain, (totalFrames - frame) / fadeOutFrames)
        }
        return max(gain, 0) * duckLevel(at: frame)
    }

    private func duckLevel(at frame: Double) -> Double {
        var level = 1.0
        var index = firstDuck(endingAfter: frame - duckFadeFrames)
        while index < ducks.count, ducks[index].start - duckFadeFrames <= frame {
            let duck = ducks[index]
            index += 1
            let depth: Double
            if frame >= duck.start, frame < duck.end {
                depth = 1
            } else if duckFadeFrames <= 0 {
                depth = 0
            } else if frame < duck.start {
                depth = 1 - (duck.start - frame) / duckFadeFrames
            } else {
                depth = 1 - (frame - duck.end) / duckFadeFrames
            }
            guard depth > 0 else { continue }
            level = min(level, 1 - depth * (1 - duckedMusicGain))
        }
        return level
    }

    private func firstDuck(endingAfter frame: Double) -> Int {
        var low = 0
        var high = ducks.count
        while low < high {
            let middle = (low + high) / 2
            if ducks[middle].end <= frame {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }
}

private final class PcmSource {
    private let asset: AVAsset
    private let track: AVAssetTrack
    private var reader: AVAssetReader?
    private var output: AVAssetReaderAudioMixOutput?
    private var pending: [Int16] = []
    private var pendingOffset = 0
    private var exhausted = false

    init(asset: AVAsset, track: AVAssetTrack) {
        self.asset = asset
        self.track = track
    }

    func read(into samples: inout [Int16], frames: Int, loops: Bool) throws {
        let channels = SlideshowAudioProducer.channelCount
        var filled = 0
        var restarted = false
        while filled < frames {
            if pendingOffset < pending.count {
                let available = (pending.count - pendingOffset) / channels
                let count = min(available, frames - filled)
                let start = pendingOffset
                for index in 0..<(count * channels) {
                    samples[filled * channels + index] = pending[start + index]
                }
                pendingOffset += count * channels
                filled += count
                continue
            }
            if try refill() { continue }
            guard loops, !restarted else { return }
            restarted = true
            reader = nil
            output = nil
            exhausted = false
        }
    }

    private func refill() throws -> Bool {
        if exhausted { return false }
        if reader == nil { try start() }
        guard let output, let reader else { return false }
        pending.removeAll(keepingCapacity: true)
        pendingOffset = 0
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length > 0 else { continue }
            let count = length / MemoryLayout<Int16>.size
            pending = [Int16](repeating: 0, count: count)
            let status = pending.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(
                    block, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else {
                throw VideoEditorError.export("Failed to read slideshow audio")
            }
            return true
        }
        if reader.status == .failed {
            throw VideoEditorError.export("Failed to decode slideshow audio", reader.error)
        }
        exhausted = true
        return false
    }

    private func start() throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(
            audioTracks: [track],
            audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: SlideshowAudioProducer.sampleRate,
                AVNumberOfChannelsKey: SlideshowAudioProducer.channelCount,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
        )
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw VideoEditorError.export("Cannot read slideshow audio track")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw VideoEditorError.export("Failed to start slideshow audio", reader.error)
        }
        self.reader = reader
        self.output = output
    }
}
