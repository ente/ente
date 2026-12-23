import AVFoundation
@preconcurrency import Flutter
import Foundation

@MainActor
public final class NativeVideoEditorPlugin: NSObject, @preconcurrency FlutterPlugin {
    private var isDetached = false
    private var progressEventSink: FlutterEventSink?
    private var frameTasks: [String: Task<Void, Never>] = [:]
    private var frameCancellationResults: [String: FlutterResult] = [:]
    private var exportTask: Task<Void, Never>?
    private var exportCancellationResult: FlutterResult?
    private let metadataReader = VideoMetadataReader()
    private lazy var frameExtractor = VideoFrameExtractor(metadataReader: metadataReader)
    private let videoExporter = VideoExportEngine()
    private let slideshowExporter = SlideshowExportEngine()
    private nonisolated let frameStreams = FrameStreamSlot()
    private var framesChannel: FlutterBasicMessageChannel?

    public static func register(with registrar: FlutterPluginRegistrar) {
        let messenger = registrar.messenger()
        let channel = FlutterMethodChannel(
            name: "native_video_editor",
            binaryMessenger: messenger
        )
        let instance = NativeVideoEditorPlugin()
        registrar.addMethodCallDelegate(instance, channel: channel)
        registrar.publish(instance)

        let progressChannel = FlutterEventChannel(
            name: "native_video_editor/progress",
            binaryMessenger: messenger
        )
        progressChannel.setStreamHandler(instance)

        let framesChannel = FlutterBasicMessageChannel(
            name: "native_video_editor/frames",
            binaryMessenger: messenger,
            codec: FlutterBinaryCodec.sharedInstance(),
            taskQueue: messenger.makeBackgroundTaskQueue?()
        )
        let frameStreams = instance.frameStreams
        framesChannel.setMessageHandler { message, reply in
            reply(frameStreams.append(message as? Data))
        }
        instance.framesChannel = framesChannel
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard !isDetached else {
            result(flutterError("PLUGIN_DETACHED", message: "Native video editor is detached"))
            return
        }
        switch call.method {
        case "getVideoInfo":
            inspectVideo(call, result: result)
        case "extractFrame":
            extractSingleFrame(call, result: result)
        case "extractTimeline":
            extractTimeline(call, result: result)
        case "cancelFrameExtraction":
            cancelFrameExtraction(call, result: result)
        case "processVideo":
            processVideo(call, result: result)
        case "exportSlideshow":
            exportSlideshow(call, result: result)
        case "renderSlideshowPhotoEnd":
            renderSlideshowPhotoEnd(call, result: result)
        case "cancelProcessing":
            cancelProcessing(result: result)
        case "openFrameStream":
            openFrameStream(call, result: result)
        case "finishFrameStream":
            finishFrameStream(result: result)
        case "cancelFrameStream":
            cancelFrameStream(result: result)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func inspectVideo(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
            let videoPath = args["videoPath"] as? String,
            !videoPath.isEmpty
        else {
            result(flutterError("INVALID_ARGS", message: "Invalid arguments"))
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                let asset = AVURLAsset(url: URL(fileURLWithPath: videoPath))
                let info = try await metadataReader.read(from: asset)
                var value = info.channelValue
                if args["includePresentationAspect"] as? Bool == true,
                    let track = try? await asset.loadTracks(withMediaType: .video).first,
                    let format = try? await track.load(.formatDescriptions).first
                {
                    let size = CMVideoFormatDescriptionGetPresentationDimensions(
                        format, usePixelAspectRatio: true, useCleanAperture: true
                    )
                    if size.width > 0, size.height > 0 {
                        value["presentationAspectRatio"] = info.rotationDegrees % 180 == 0
                            ? size.width / size.height : size.height / size.width
                    }
                }
                guard !isDetached else { return }
                result(value)
            } catch {
                guard !isDetached else { return }
                result(flutterError(error, defaultCode: "INFO_ERROR"))
            }
        }
    }

    private func extractSingleFrame(
        _ call: FlutterMethodCall,
        result: @escaping FlutterResult
    ) {
        guard let args = call.arguments as? [String: Any],
            let outputPath = args["outputPath"] as? String,
            !outputPath.isEmpty,
            let positionMs = int64(args["positionMs"])
        else {
            result(flutterError("INVALID_ARGS", message: "Invalid frame arguments"))
            return
        }
        startFrameExtraction(
            args: args,
            requestID: UUID().uuidString,
            outputPaths: [outputPath],
            positionsMs: [positionMs],
            result: result
        )
    }

    private func extractTimeline(
        _ call: FlutterMethodCall,
        result: @escaping FlutterResult
    ) {
        guard let args = call.arguments as? [String: Any],
            let requestID = args["requestId"] as? String,
            !requestID.isEmpty,
            let outputPaths = args["outputPaths"] as? [String],
            outputPaths.allSatisfy({ !$0.isEmpty }),
            let positions = args["positionsMs"] as? [NSNumber]
        else {
            result(flutterError("INVALID_ARGS", message: "Invalid timeline arguments"))
            return
        }
        startFrameExtraction(
            args: args,
            requestID: requestID,
            outputPaths: outputPaths,
            positionsMs: positions.map(\.int64Value),
            result: result
        )
    }

    private func startFrameExtraction(
        args: [String: Any],
        requestID: String,
        outputPaths: [String],
        positionsMs: [Int64],
        result: @escaping FlutterResult
    ) {
        guard frameTasks[requestID] == nil else {
            result(
                flutterError(
                    "DUPLICATE_REQUEST",
                    message: "Frame request ID is already active",
                    details: requestID
                ))
            return
        }
        let request: VideoFrameRequest
        do {
            request = try makeFrameRequest(
                args: args,
                outputPaths: outputPaths,
                positionsMs: positionsMs
            )
        } catch {
            result(flutterError(error, defaultCode: "INVALID_ARGS"))
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            let value: Any
            do {
                let extraction = try await frameExtractor.extract(request)
                value = extraction.channelValue(outputPaths: outputPaths)
            } catch is CancellationError {
                value = flutterError(
                    "FRAME_CANCELLED",
                    message: "Frame extraction was cancelled",
                    details: requestID
                )
            } catch {
                value = flutterError(error, defaultCode: "FRAME_EXTRACTION_ERROR")
            }
            finishFrameRequest(requestID: requestID, result: result, value: value)
        }
        frameTasks[requestID] = task
    }

    private func cancelFrameExtraction(
        _ call: FlutterMethodCall,
        result: @escaping FlutterResult
    ) {
        guard let args = call.arguments as? [String: Any],
            let requestID = args["requestId"] as? String
        else {
            result(flutterError("INVALID_ARGS", message: "Missing frame request ID"))
            return
        }
        guard let task = frameTasks[requestID] else {
            result(nil)
            return
        }
        guard frameCancellationResults[requestID] == nil else {
            result(nil)
            return
        }
        frameCancellationResults[requestID] = result
        task.cancel()
    }

    private func finishFrameRequest(
        requestID: String,
        result: @escaping FlutterResult,
        value: Any
    ) {
        guard frameTasks.removeValue(forKey: requestID) != nil else { return }
        let cancellationResult = frameCancellationResults.removeValue(forKey: requestID)
        guard !isDetached else { return }
        result(value)
        cancellationResult?(nil)
    }

    private func processVideo(
        _ call: FlutterMethodCall,
        result: @escaping FlutterResult
    ) {
        guard exportTask == nil else {
            result(flutterError("CONCURRENT_EXPORT", message: "A video export is already active"))
            return
        }
        guard let args = call.arguments as? [String: Any],
            let outputPath = args["outputPath"] as? String,
            !outputPath.isEmpty
        else {
            result(flutterError("INVALID_ARGS", message: "Invalid arguments"))
            return
        }
        let request: VideoEditRequest
        do {
            request = try makeEditRequest(args: args)
        } catch {
            result(flutterError(error, defaultCode: "INVALID_ARGS"))
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            let value: Any
            do {
                let export = try await videoExporter.export(request) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, !isDetached else { return }
                        progressEventSink?(progress)
                    }
                }
                value = [
                    "outputPath": outputPath,
                    "isReEncoded": export.isReEncoded,
                ]
            } catch is CancellationError {
                value = flutterError("PROCESS_CANCELLED", message: "Export cancelled")
            } catch {
                value = flutterError(error, defaultCode: "PROCESS_ERROR")
            }
            finishExport(result: result, value: value)
        }
        exportTask = task
    }

    private func exportSlideshow(
        _ call: FlutterMethodCall,
        result: @escaping FlutterResult
    ) {
        guard exportTask == nil else {
            result(flutterError("CONCURRENT_EXPORT", message: "A video export is already active"))
            return
        }
        guard let args = call.arguments as? [String: Any],
            let outputPath = args["outputPath"] as? String,
            !outputPath.isEmpty
        else {
            result(flutterError("INVALID_ARGS", message: "Invalid arguments"))
            return
        }
        let request: SlideshowExportRequest
        do {
            request = try makeSlideshowRequest(args: args, outputPath: outputPath)
        } catch {
            result(flutterError(error, defaultCode: "INVALID_ARGS"))
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            let value: Any
            do {
                _ = try await slideshowExporter.export(request) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, !isDetached else { return }
                        progressEventSink?(progress)
                    }
                }
                value = ["outputPath": outputPath]
            } catch is CancellationError {
                value = flutterError("PROCESS_CANCELLED", message: "Export cancelled")
            } catch {
                value = flutterError(error, defaultCode: "PROCESS_ERROR")
            }
            finishExport(result: result, value: value)
        }
        exportTask = task
    }

    private func renderSlideshowPhotoEnd(
        _ call: FlutterMethodCall,
        result: @escaping FlutterResult
    ) {
        guard exportTask == nil else {
            result(flutterError("CONCURRENT_EXPORT", message: "A video export is already active"))
            return
        }
        guard let args = call.arguments as? [String: Any],
            let photoValue = args["photo"] as? [String: Any],
            let outputPath = args["outputPath"] as? String, !outputPath.isEmpty,
            let width = int(args["width"]),
            let height = int(args["height"]),
            let frameRate = int(args["frameRate"])
        else {
            result(flutterError("INVALID_ARGS", message: "Invalid slideshow photo ending arguments"))
            return
        }
        let photo: SlideshowItem
        do {
            photo = try makeSlideshowItem(photoValue)
        } catch {
            result(flutterError(error, defaultCode: "INVALID_ARGS"))
            return
        }
        exportTask = Task { [weak self] in
            guard let self else { return }
            let value: Any?
            do {
                try await slideshowExporter.renderPhotoEnd(
                    photo,
                    outputURL: URL(fileURLWithPath: outputPath),
                    width: width,
                    height: height,
                    frameRate: frameRate
                )
                value = nil
            } catch is CancellationError {
                value = flutterError("PROCESS_CANCELLED", message: "Export cancelled")
            } catch {
                value = flutterError(error, defaultCode: "PROCESS_ERROR")
            }
            finishExport(result: result, value: value)
        }
    }

    private func cancelProcessing(result: @escaping FlutterResult) {
        guard let exportTask else {
            result(nil)
            return
        }
        guard exportCancellationResult == nil else {
            result(nil)
            return
        }
        exportCancellationResult = result
        exportTask.cancel()
    }

    private func openFrameStream(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
            let outputPath = args["outputPath"] as? String,
            !outputPath.isEmpty,
            let width = int(args["width"]),
            let height = int(args["height"]),
            let frameRate = int(args["frameRate"]),
            let bitrate = int(args["bitrate"])
        else {
            result(flutterError("INVALID_ARGS", message: "Invalid frame stream arguments"))
            return
        }
        do {
            let stream = try VideoFrameStream(
                request: VideoFrameStreamRequest(
                    outputURL: URL(fileURLWithPath: outputPath),
                    width: width,
                    height: height,
                    frameRate: frameRate,
                    bitrate: bitrate
                )
            )
            guard frameStreams.open(stream) else {
                result(
                    flutterError(
                        "CONCURRENT_EXPORT", message: "A video frame stream is already open"))
                return
            }
            Task { [weak self] in
                do {
                    try await stream.start()
                    guard let self, !isDetached else { return }
                    result(nil)
                } catch {
                    guard let self else { return }
                    frameStreams.release(stream)
                    guard !isDetached else { return }
                    result(flutterError(error, defaultCode: "PROCESS_ERROR"))
                }
            }
        } catch {
            result(flutterError(error, defaultCode: "PROCESS_ERROR"))
        }
    }

    private func finishFrameStream(result: @escaping FlutterResult) {
        guard let stream = frameStreams.close() else {
            result(flutterError("INVALID_ARGS", message: "No video frame stream is open"))
            return
        }
        Task { [weak self] in
            do {
                let url = try await stream.finish()
                guard let self, !isDetached else { return }
                result(["outputPath": url.path])
            } catch {
                guard let self, !isDetached else { return }
                result(
                    error is CancellationError
                        ? flutterError("PROCESS_CANCELLED", message: "Export cancelled")
                        : flutterError(error, defaultCode: "PROCESS_ERROR")
                )
            }
        }
    }

    private func cancelFrameStream(result: @escaping FlutterResult) {
        guard let stream = frameStreams.close() else {
            result(nil)
            return
        }
        Task { [weak self] in
            await stream.cancel()
            guard let self, !isDetached else { return }
            result(nil)
        }
    }

    private func finishExport(result: @escaping FlutterResult, value: Any?) {
        guard exportTask != nil else { return }
        exportTask = nil
        let cancellationResult = exportCancellationResult
        exportCancellationResult = nil
        guard !isDetached else { return }
        result(value)
        cancellationResult?(nil)
    }

    private func makeFrameRequest(
        args: [String: Any],
        outputPaths: [String],
        positionsMs: [Int64]
    ) throws -> VideoFrameRequest {
        guard let inputPath = args["inputPath"] as? String,
            !inputPath.isEmpty,
            outputPaths.allSatisfy({ !$0.isEmpty }),
            let maxWidth = int(args["maxWidth"]),
            let maxHeight = int(args["maxHeight"]),
            let quality = int(args["quality"]),
            let policyValue = args["policy"] as? String
        else {
            throw VideoEditorError.invalidRequest("Invalid frame extraction arguments")
        }
        let policy: VideoFramePolicy
        switch policyValue {
        case "precise": policy = .precise
        case "nearestSync": policy = .nearestSync
        default:
            throw VideoEditorError.invalidRequest("Invalid frame policy")
        }
        return try VideoFrameRequest(
            inputURL: URL(fileURLWithPath: inputPath),
            outputURLs: outputPaths.map { URL(fileURLWithPath: $0) },
            positionsMs: positionsMs,
            maxWidth: maxWidth,
            maxHeight: maxHeight,
            quality: quality,
            policy: policy
        )
    }

    private func makeEditRequest(args: [String: Any]) throws -> VideoEditRequest {
        guard let inputPath = args["inputPath"] as? String,
            !inputPath.isEmpty,
            let outputPath = args["outputPath"] as? String,
            !outputPath.isEmpty
        else {
            throw VideoEditorError.invalidRequest("Invalid video paths")
        }
        let cropValues = [
            int(args["cropX"]),
            int(args["cropY"]),
            int(args["cropWidth"]),
            int(args["cropHeight"]),
        ]
        guard cropValues.allSatisfy({ $0 == nil }) || cropValues.allSatisfy({ $0 != nil }) else {
            throw VideoEditorError.invalidRequest("Crop values must be provided together")
        }
        let crop =
            cropValues[0] == nil
            ? nil
            : try VideoCrop(
                x: cropValues[0]!,
                y: cropValues[1]!,
                width: cropValues[2]!,
                height: cropValues[3]!
            )
        return try VideoEditRequest(
            inputURL: URL(fileURLWithPath: inputPath),
            outputURL: URL(fileURLWithPath: outputPath),
            trimStartMs: int64(args["trimStartMs"]),
            trimEndMs: int64(args["trimEndMs"]),
            rotateDegrees: int(args["rotateDegrees"]),
            crop: crop,
            speed: double(args["speed"]) ?? 1
        )
    }

    private func makeSlideshowRequest(
        args: [String: Any],
        outputPath: String
    ) throws -> SlideshowExportRequest {
        guard let width = int(args["width"]),
            let height = int(args["height"]),
            let frameRate = int(args["frameRate"]),
            let crossfadeMs = int64(args["crossfadeMs"]),
            let videoBitrate = int(args["videoBitrate"]),
            let itemValues = args["items"] as? [[String: Any]]
        else {
            throw VideoEditorError.invalidRequest("Invalid slideshow arguments")
        }
        let items = try itemValues.map(makeSlideshowItem)
        var music: SlideshowMusic?
        if let musicValue = args["music"] as? [String: Any] {
            guard let path = musicValue["path"] as? String, !path.isEmpty,
                let fadeInMs = int64(musicValue["fadeInMs"]),
                let fadeOutMs = int64(musicValue["fadeOutMs"]),
                let duckedVolume = double(musicValue["duckedVolume"]),
                let duckFadeMs = int64(musicValue["duckFadeMs"])
            else {
                throw VideoEditorError.invalidRequest("Invalid slideshow music")
            }
            music = try SlideshowMusic(
                url: URL(fileURLWithPath: path),
                fadeInMs: fadeInMs,
                fadeOutMs: fadeOutMs,
                duckedVolume: duckedVolume,
                duckFadeMs: duckFadeMs
            )
        }
        let opening: SlideshowOpening?
        if let openingValue = args["opening"], !(openingValue is NSNull) {
            guard let values = openingValue as? [String: Any],
                let path = values["path"] as? String, !path.isEmpty,
                let holdMs = int64(values["holdMs"]),
                let fadeMs = int64(values["fadeMs"])
            else {
                throw VideoEditorError.invalidRequest("Invalid slideshow opening")
            }
            opening = try SlideshowOpening(
                url: URL(fileURLWithPath: path),
                holdMs: holdMs,
                fadeMs: fadeMs,
                subtitleURL: (values["subtitlePath"] as? String).map { URL(fileURLWithPath: $0) },
                titleOpacity: (values["titleOpacity"] as? [NSNumber])?.map(\.doubleValue) ?? [],
                subtitleOpacity: (values["subtitleOpacity"] as? [NSNumber])?.map(\.doubleValue) ?? [],
                arrivalOffsetY: double(values["arrivalOffsetY"]) ?? 0
            )
        } else {
            opening = nil
        }
        let endingURL: URL?
        if let endingPath = args["endingPath"], !(endingPath is NSNull) {
            guard let path = endingPath as? String, !path.isEmpty else {
                throw VideoEditorError.invalidRequest("Invalid slideshow ending")
            }
            endingURL = URL(fileURLWithPath: path)
        } else {
            endingURL = nil
        }
        return try SlideshowExportRequest(
            outputURL: URL(fileURLWithPath: outputPath),
            width: width,
            height: height,
            frameRate: frameRate,
            crossfadeMs: crossfadeMs,
            videoBitrate: videoBitrate,
            items: items,
            music: music,
            opening: opening,
            endingURL: endingURL
        )
    }

    private func makeSlideshowItem(_ value: [String: Any]) throws -> SlideshowItem {
        guard let path = value["path"] as? String, !path.isEmpty,
            let type = value["type"] as? String
        else {
            throw VideoEditorError.invalidRequest("Invalid slideshow item")
        }
        let url = URL(fileURLWithPath: path)
        let useViewerFraming = value["useViewerFraming"] as? Bool ?? false
        switch type {
        case "photo":
            guard let durationMs = int64(value["durationMs"]),
                let startScale = double(value["startScale"]),
                let endScale = double(value["endScale"]),
                let startX = double(value["startX"]),
                let startY = double(value["startY"]),
                let endX = double(value["endX"]),
                let endY = double(value["endY"])
            else {
                throw VideoEditorError.invalidRequest("Invalid slideshow photo")
            }
            return .photo(
                url: url,
                durationMs: durationMs,
                motion: try SlideshowMotion(
                    startScale: startScale,
                    endScale: endScale,
                    startOffset: CGPoint(x: startX, y: startY),
                    endOffset: CGPoint(x: endX, y: endY),
                    holdMs: int64(value["holdMs"]) ?? 0,
                    useViewerFraming: useViewerFraming,
                    backgroundURL: (value["backgroundPath"] as? String).map { URL(fileURLWithPath: $0) }
                )
            )
        case "video":
            let scale = double(value["scale"])
            if let scale, !scale.isFinite || scale <= 0 {
                throw VideoEditorError.invalidRequest("Video scale must be finite and positive")
            }
            return .video(
                url: url,
                isMuted: (value["isMuted"] as? Bool) ?? false,
                maxDurationMs: int64(value["maxDurationMs"]),
                useViewerFraming: useViewerFraming,
                scale: scale
            )
        default:
            throw VideoEditorError.invalidRequest("Invalid slideshow item type")
        }
    }

    private func int(_ value: Any?) -> Int? {
        (value as? NSNumber)?.intValue
    }

    private func int64(_ value: Any?) -> Int64? {
        (value as? NSNumber)?.int64Value
    }

    private func double(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    private func flutterError(
        _ error: Error,
        defaultCode: String
    ) -> FlutterError {
        guard let videoError = error as? VideoEditorError else {
            return flutterError(
                defaultCode,
                message: error.localizedDescription,
                details: String(describing: error)
            )
        }
        let code: String
        switch videoError {
        case .invalidRequest: code = "INVALID_ARGS"
        case .metadataUnavailable: code = defaultCode
        case .frameExtraction: code = "FRAME_EXTRACTION_ERROR"
        case .frameWrite: code = "FRAME_WRITE_ERROR"
        case .invalidTimeRange: code = "INVALID_TIME_RANGE"
        case .composition: code = "COMPOSITION_ERROR"
        case .export: code = defaultCode
        }
        return flutterError(
            code,
            message: videoError.message,
            details: videoError.underlyingError.map(String.init(describing:))
        )
    }

    private func flutterError(
        _ code: String,
        message: String,
        details: Any? = nil
    ) -> FlutterError {
        FlutterError(code: code, message: message, details: details)
    }

    public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
        guard !isDetached else { return }
        isDetached = true
        progressEventSink = nil
        frameTasks.values.forEach { $0.cancel() }
        frameTasks.removeAll()
        frameCancellationResults.removeAll()
        exportTask?.cancel()
        exportTask = nil
        exportCancellationResult = nil
        framesChannel?.setMessageHandler(nil)
        framesChannel = nil
        if let stream = frameStreams.close() {
            Task { await stream.cancel() }
        }
    }
}

private final class FrameStreamSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var stream: VideoFrameStream?

    func open(_ stream: VideoFrameStream) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard self.stream == nil else { return false }
        self.stream = stream
        return true
    }

    func close() -> VideoFrameStream? {
        lock.lock()
        defer { lock.unlock() }
        let stream = self.stream
        self.stream = nil
        return stream
    }

    func release(_ stream: VideoFrameStream) {
        lock.lock()
        defer { lock.unlock() }
        if self.stream === stream { self.stream = nil }
    }

    func append(_ rgba: Data?) -> Data {
        lock.lock()
        let stream = self.stream
        lock.unlock()
        guard let stream, let rgba else {
            return failure("No video frame stream is open")
        }
        do {
            try stream.append(rgba: rgba)
            return Data([1])
        } catch let error as VideoEditorError {
            let cause = error.underlyingError.map { ": \($0.localizedDescription)" } ?? ""
            return failure(error.message + cause)
        } catch {
            return failure(error.localizedDescription)
        }
    }

    private func failure(_ message: String) -> Data {
        Data([0]) + Data(message.utf8)
    }
}

private extension VideoMetadata {
    var channelValue: [String: Any] {
        var value: [String: Any] = [
            "duration": durationMs,
            "width": width,
            "height": height,
            "displayWidth": displayWidth,
            "displayHeight": displayHeight,
            "rotation": rotationDegrees,
        ]
        if let bitrate { value["bitrate"] = bitrate }
        if let frameRate { value["frameRate"] = frameRate }
        return value
    }
}

private extension VideoFrameExtractionResult {
    func channelValue(outputPaths: [String]) -> [String: Any] {
        [
            "videoInfo": videoInfo.channelValue,
            "frames": zip(frames, outputPaths).map { frame, outputPath in
                [
                    "outputPath": outputPath,
                    "width": frame.width,
                    "height": frame.height,
                ] as [String: Any]
            },
        ]
    }
}

extension NativeVideoEditorPlugin: @preconcurrency FlutterStreamHandler {
    public func onListen(
        withArguments arguments: Any?,
        eventSink events: @escaping FlutterEventSink
    ) -> FlutterError? {
        if !isDetached { progressEventSink = events }
        return nil
    }

    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        progressEventSink = nil
        return nil
    }
}
