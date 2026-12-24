import AVFoundation

public struct VideoMetadata: Equatable, Sendable {
    public let durationMs: Int64
    public let width: Int
    public let height: Int
    public let displayWidth: Int
    public let displayHeight: Int
    public let rotationDegrees: Int
    public let bitrate: Int64?
    public let frameRate: Double?

    public init(
        durationMs: Int64,
        width: Int,
        height: Int,
        displayWidth: Int,
        displayHeight: Int,
        rotationDegrees: Int,
        bitrate: Int64?,
        frameRate: Double?
    ) {
        self.durationMs = durationMs
        self.width = width
        self.height = height
        self.displayWidth = displayWidth
        self.displayHeight = displayHeight
        self.rotationDegrees = rotationDegrees
        self.bitrate = bitrate
        self.frameRate = frameRate
    }
}

public enum VideoFramePolicy: Sendable {
    case precise
    case nearestSync
}

public struct VideoFrameRequest: Sendable {
    public let inputURL: URL
    public let outputURLs: [URL]
    public let positionsMs: [Int64]
    public let maxWidth: Int
    public let maxHeight: Int
    public let quality: Int
    public let policy: VideoFramePolicy

    public init(
        inputURL: URL,
        outputURLs: [URL],
        positionsMs: [Int64],
        maxWidth: Int,
        maxHeight: Int,
        quality: Int,
        policy: VideoFramePolicy
    ) throws {
        let inputURL = inputURL.standardizedFileURL.resolvingSymlinksInPath()
        let outputURLs = outputURLs.map {
            $0.standardizedFileURL.resolvingSymlinksInPath()
        }
        guard FileManager.default.fileExists(atPath: inputURL.path),
            !positionsMs.isEmpty,
            positionsMs.count == outputURLs.count,
            positionsMs.allSatisfy({ $0 >= 0 }),
            !outputURLs.contains(inputURL),
            Set(outputURLs.map(\.path)).count == outputURLs.count,
            maxWidth > 0,
            maxHeight > 0,
            (1...100).contains(quality)
        else {
            throw VideoEditorError.invalidRequest("Invalid frame extraction request")
        }
        self.inputURL = inputURL
        self.outputURLs = outputURLs
        self.positionsMs = positionsMs
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.quality = quality
        self.policy = policy
    }
}

public struct VideoFrameResult: Equatable, Sendable {
    public let outputURL: URL
    public let width: Int
    public let height: Int
}

public struct VideoFrameExtractionResult: Equatable, Sendable {
    public let videoInfo: VideoMetadata
    public let frames: [VideoFrameResult]
}

public struct VideoCrop: Equatable, Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) throws {
        guard x >= 0, y >= 0, width > 0, height > 0 else {
            throw VideoEditorError.invalidRequest("Invalid crop rectangle")
        }
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct VideoEditRequest: Sendable {
    public let inputURL: URL
    public let outputURL: URL
    public let trimStartMs: Int64?
    public let trimEndMs: Int64?
    public let rotateDegrees: Int?
    public let crop: VideoCrop?
    public let speed: Double

    public init(
        inputURL: URL,
        outputURL: URL,
        trimStartMs: Int64?,
        trimEndMs: Int64?,
        rotateDegrees: Int?,
        crop: VideoCrop?,
        speed: Double
    ) throws {
        let inputURL = inputURL.standardizedFileURL.resolvingSymlinksInPath()
        let outputURL = outputURL.standardizedFileURL.resolvingSymlinksInPath()
        guard inputURL != outputURL,
            FileManager.default.fileExists(atPath: inputURL.path),
            (trimStartMs == nil) == (trimEndMs == nil),
            trimStartMs == nil || (trimStartMs! >= 0 && trimStartMs! < trimEndMs!),
            rotateDegrees == nil || [0, 90, 180, 270].contains(rotateDegrees!),
            speed.isFinite,
            speed > 0
        else {
            throw VideoEditorError.invalidRequest("Invalid video processing request")
        }
        self.inputURL = inputURL
        self.outputURL = outputURL
        self.trimStartMs = trimStartMs
        self.trimEndMs = trimEndMs
        self.rotateDegrees = rotateDegrees
        self.crop = crop
        self.speed = speed
    }
}

public struct VideoEditResult: Equatable, Sendable {
    public let outputURL: URL
    public let isReEncoded: Bool
}

public enum VideoEditorError: LocalizedError {
    case invalidRequest(String)
    case metadataUnavailable(String, Error? = nil)
    case frameExtraction(String, Error? = nil)
    case frameWrite(String, Error? = nil)
    case invalidTimeRange(String)
    case composition(String, Error? = nil)
    case export(String, Error? = nil)

    public var message: String {
        switch self {
        case .invalidRequest(let message),
            .metadataUnavailable(let message, _),
            .frameExtraction(let message, _),
            .frameWrite(let message, _),
            .invalidTimeRange(let message),
            .composition(let message, _),
            .export(let message, _):
            return message
        }
    }

    public var errorDescription: String? { message }

    public var underlyingError: Error? {
        switch self {
        case .metadataUnavailable(_, let error),
            .frameExtraction(_, let error),
            .frameWrite(_, let error),
            .composition(_, let error),
            .export(_, let error):
            return error
        case .invalidRequest, .invalidTimeRange:
            return nil
        }
    }
}

public struct SlideshowMotion: Sendable {
    public let startScale: Double
    public let endScale: Double
    public let startOffset: CGPoint
    public let endOffset: CGPoint
    let holdMs: Int64
    let useViewerFraming: Bool
    let backgroundURL: URL?

    public init(
        startScale: Double,
        endScale: Double,
        startOffset: CGPoint,
        endOffset: CGPoint,
        holdMs: Int64 = 0,
        useViewerFraming: Bool = false,
        backgroundURL: URL? = nil
    ) throws {
        let values = [
            startScale, endScale,
            startOffset.x, startOffset.y,
            endOffset.x, endOffset.y,
        ]
        guard values.allSatisfy(\.isFinite), startScale > 0, endScale > 0, holdMs >= 0 else {
            throw VideoEditorError.invalidRequest("Invalid slideshow motion")
        }
        self.startScale = startScale
        self.endScale = endScale
        self.startOffset = startOffset
        self.endOffset = endOffset
        self.holdMs = holdMs
        self.useViewerFraming = useViewerFraming
        self.backgroundURL = backgroundURL?.standardizedFileURL.resolvingSymlinksInPath()
    }
}

public enum SlideshowItem: Sendable {
    case photo(url: URL, durationMs: Int64, motion: SlideshowMotion)
    case video(url: URL, isMuted: Bool, maxDurationMs: Int64?, useViewerFraming: Bool = false, scale: Double? = nil)

    var useViewerFraming: Bool {
        switch self {
        case .photo(_, _, let motion): return motion.useViewerFraming
        case .video(_, _, _, let useViewerFraming, _): return useViewerFraming
        }
    }

    public var url: URL {
        switch self {
        case .photo(let url, _, _), .video(let url, _, _, _, _):
            return url
        }
    }
}

public struct SlideshowMusic: Sendable {
    public let url: URL
    public let fadeInMs: Int64
    public let fadeOutMs: Int64
    public let duckedVolume: Double
    public let duckFadeMs: Int64

    public init(
        url: URL,
        fadeInMs: Int64,
        fadeOutMs: Int64,
        duckedVolume: Double,
        duckFadeMs: Int64
    ) throws {
        guard fadeInMs >= 0, fadeOutMs >= 0, duckFadeMs >= 0, (0...1).contains(duckedVolume)
        else {
            throw VideoEditorError.invalidRequest("Invalid slideshow music")
        }
        self.url = url.standardizedFileURL.resolvingSymlinksInPath()
        self.fadeInMs = fadeInMs
        self.fadeOutMs = fadeOutMs
        self.duckedVolume = duckedVolume
        self.duckFadeMs = duckFadeMs
    }
}

public struct SlideshowOpening: Sendable {
    public let url: URL
    public let holdMs: Int64
    public let fadeMs: Int64

    public let subtitleURL: URL?
    public let titleOpacity: [Double]
    public let subtitleOpacity: [Double]
    public let arrivalOffsetY: Double

    public init(
        url: URL, holdMs: Int64, fadeMs: Int64, subtitleURL: URL? = nil,
        titleOpacity: [Double] = [], subtitleOpacity: [Double] = [], arrivalOffsetY: Double = 0
    ) throws {
        guard url.isFileURL, holdMs > 0, fadeMs > 0 else {
            throw VideoEditorError.invalidRequest("Invalid slideshow opening")
        }
        guard titleOpacity.allSatisfy({ (0...1).contains($0) }),
            subtitleOpacity.allSatisfy({ (0...1).contains($0) }),
            (0...0.5).contains(arrivalOffsetY),
            subtitleURL == nil || (subtitleURL?.isFileURL == true &&
                !titleOpacity.isEmpty && titleOpacity.count == subtitleOpacity.count)
        else {
            throw VideoEditorError.invalidRequest("Invalid slideshow opening animation")
        }
        self.url = url.standardizedFileURL.resolvingSymlinksInPath()
        self.holdMs = holdMs
        self.fadeMs = fadeMs
        self.subtitleURL = subtitleURL?.standardizedFileURL.resolvingSymlinksInPath()
        self.titleOpacity = titleOpacity
        self.subtitleOpacity = subtitleOpacity
        self.arrivalOffsetY = arrivalOffsetY
    }
}

public struct SlideshowExportRequest: Sendable {
    public let outputURL: URL
    public let width: Int
    public let height: Int
    public let frameRate: Int
    public let crossfadeMs: Int64
    public let videoBitrate: Int
    public let items: [SlideshowItem]
    public let music: SlideshowMusic?
    public let opening: SlideshowOpening?
    public let endingURL: URL?

    public init(
        outputURL: URL,
        width: Int,
        height: Int,
        frameRate: Int,
        crossfadeMs: Int64,
        videoBitrate: Int,
        items: [SlideshowItem],
        music: SlideshowMusic?,
        opening: SlideshowOpening? = nil,
        endingURL: URL? = nil
    ) throws {
        let outputURL = outputURL.standardizedFileURL.resolvingSymlinksInPath()
        let inputURLs = items.map { $0.url.standardizedFileURL.resolvingSymlinksInPath() }
        let endingURL = endingURL?.standardizedFileURL.resolvingSymlinksInPath()
        guard !items.isEmpty,
            width > 0, height > 0, width % 2 == 0, height % 2 == 0,
            (1...60).contains(frameRate),
            crossfadeMs >= 0,
            videoBitrate > 0,
            inputURLs.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }),
            !inputURLs.contains(outputURL),
            music.map({ FileManager.default.fileExists(atPath: $0.url.path) && $0.url != outputURL })
                ?? true
        else {
            throw VideoEditorError.invalidRequest("Invalid slideshow export request")
        }
        for item in items {
            if case .photo(_, let durationMs, _) = item,
                durationMs <= 0 || crossfadeMs > durationMs
            {
                throw VideoEditorError.invalidRequest("Photo durations must exceed the crossfade")
            }
            if case .photo(_, _, let motion) = item, let background = motion.backgroundURL,
                background == outputURL || !FileManager.default.fileExists(atPath: background.path)
            {
                throw VideoEditorError.invalidRequest("Invalid slideshow background")
            }
            if case .video(_, _, let maxDurationMs?, _, _) = item,
                maxDurationMs <= 0 || crossfadeMs > maxDurationMs
            {
                throw VideoEditorError.invalidRequest("Video clips must exceed the crossfade")
            }
        }
        if let opening {
            if case .photo(_, let durationMs, _) = items[0] {
                guard opening.holdMs <= durationMs, opening.fadeMs <= durationMs - opening.holdMs else {
                    throw VideoEditorError.invalidRequest("Slideshow opening must fit in the first photo")
                }
            } else if opening.subtitleURL == nil {
                throw VideoEditorError.invalidRequest("Slideshow opening requires a first photo")
            }
            for url in [opening.url, opening.subtitleURL].compactMap({ $0 }) {
                guard url != outputURL,
                    (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                else {
                    throw VideoEditorError.invalidRequest("Invalid slideshow opening file")
                }
            }
        }
        if let endingURL {
            guard case .photo = items[items.count - 1],
                endingURL.isFileURL, endingURL != outputURL,
                (try? endingURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile)
                    == true
            else {
                throw VideoEditorError.invalidRequest("Invalid slideshow ending")
            }
        }
        self.outputURL = outputURL
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.crossfadeMs = crossfadeMs
        self.videoBitrate = videoBitrate
        self.items = items
        self.music = music
        self.opening = opening
        self.endingURL = endingURL
    }
}
