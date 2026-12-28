import AVFoundation
import CoreMedia
import Foundation
import Testing

@testable import Space

struct ClipTests {
    @Test func aClipStartsWithTheFirstTwentySeconds() {
        let long = ClipEdit(duration: 95)
        #expect(long.start == 0 && long.end == 20 && long.cover == 0 && !long.isMuted)
        #expect(ClipEdit(duration: 7.5).length == 7.5)
    }

    @Test func theEndsKeepAClipBetweenOneAndTwentySeconds() {
        var edit = ClipEdit(duration: 60)
        edit.moveEnd(to: 50)
        #expect(edit.start == 0 && edit.end == 20)
        edit.moveStart(to: 19.8)
        #expect(edit.start == 19 && edit.end == 20)
        edit.moveEnd(to: 3)
        #expect(edit.start == 19 && edit.end == 20)
        edit.moveEnd(to: 90)
        #expect(edit.end == 39)
        edit.moveStart(to: -4)
        #expect(edit.start == 19 && edit.length == 20)

        var short = ClipEdit(duration: 0.4)
        short.moveStart(to: 0.3)
        short.moveEnd(to: 0.1)
        #expect(short.start == 0 && short.end == 0.4)
    }

    @Test func slidingKeepsTheLength() {
        var edit = ClipEdit(duration: 30)
        edit.moveEnd(to: 12)
        edit.slide(to: 5)
        #expect(edit.start == 5 && edit.end == 17)
        edit.slide(to: 100)
        #expect(edit.start == 18 && edit.end == 30)
        edit.slide(to: -1)
        #expect(edit.start == 0 && edit.end == 12)
    }

    @Test func theCoverStaysInsideTheClip() {
        var edit = ClipEdit(duration: 30)
        edit.moveCover(to: 25)
        #expect(edit.cover < 20 && edit.cover > 19.99)
        edit.moveEnd(to: 10)
        #expect(edit.cover < 10 && edit.cover > 9.99)
        edit.slide(to: 15)
        #expect(edit.cover == 15)
        edit.moveCover(to: 0)
        #expect(edit.cover == 15)
    }

    @Test(arguments: [
        (3840, 2160, 1920, 1080), (2160, 3840, 1080, 1920), (4032, 3024, 1440, 1080),
        (1170, 2532, 886, 1920), (1280, 720, 1280, 720), (853, 479, 852, 478), (1, 1, 2, 2),
    ])
    func aPictureFitsAndIsNeverScaledUp(width: Int, height: Int, toWidth: Int, toHeight: Int) {
        let size = ClipRules.size(for: CGSize(width: width, height: height))
        #expect(size == CGSize(width: toWidth, height: toHeight))
    }

    @Test func anExportCoversWholeFrames() {
        let source = ClipSource(
            file: .temporaryDirectory, duration: 40, size: CGSize(width: 3, height: 2),
            origin: CMTime(value: 1, timescale: 10), hasSound: false)
        var edit = ClipEdit(duration: 40)
        edit.slide(to: 8.37)
        let full = source.range(of: edit)
        #expect(full.start == CMTime(value: 254, timescale: 30))
        #expect(full.duration == CMTime(value: 20, timescale: 1))
        edit.moveEnd(to: 18.12)
        #expect(source.range(of: edit).duration == CMTime(value: 292, timescale: 30))
    }

    @Test func aDurationRoundsUpAndStopsAtTwentySeconds() {
        #expect(ClipRules.milliseconds(CMTime(value: 1, timescale: 3)) == 334)
        #expect(ClipRules.milliseconds(CMTime(value: 5, timescale: 1)) == 5_000)
        #expect(ClipRules.milliseconds(CMTime(value: 20, timescale: 1)) == 20_000)
        #expect(ClipRules.milliseconds(CMTime(value: 20_001, timescale: 1_000)) == nil)
        #expect(ClipRules.milliseconds(.zero) == nil && ClipRules.milliseconds(.indefinite) == nil)
    }

    @Test func aClipThatIsTooLargeIsRefused() throws {
        try ClipRules.check(bytes: 15_728_598)
        #expect(throws: ClipError.tooLarge) { try ClipRules.check(bytes: 15_728_599) }
    }

    @Test func editingAClipTakesANewRequest() {
        var draft = PostDraft()
        draft.photos = ["clip"]
        draft.clips["clip"] = ClipEdit(duration: 9)
        let first = draft.request
        draft.clips["clip"] = ClipEdit(duration: 9)
        #expect(draft.request == first)
        draft.clips["clip"]?.moveCover(to: 4)
        #expect(draft.request != first)
    }

    @Test @MainActor func aPictureHasItsBlurUntilItLoads() throws {
        let pictures = SpacePictures()
        pictures.note(thumbHash: "1QcSHQRnh493V4dIh4eXh1h4kJUI", for: "a")
        pictures.note(thumbHash: "not a hash", for: "b")
        let blur = try #require(pictures.blur("a"))
        #expect(blur.size.width <= 32 && blur.size.height <= 32)
        #expect(pictures.blur("a") === blur)
        #expect(pictures.blur("b") == nil && pictures.blur("c") == nil)
    }

    @Test func theCoverIsAsSharpAsTheTurnedVideo() async throws {
        let folder = try newFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appending(path: "input.mov")
        let output = folder.appending(path: "output.mp4")
        try await writeTestClip(
            to: input, width: 1920, height: 1080, frames: 30,
            transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0))

        let source = try await ClipSource(input)
        #expect(source.size == CGSize(width: 1080, height: 1920))
        let still = try await source.still(at: 0)
        #expect(max(still.width, still.height) == 960)

        let edit = ClipEdit(duration: source.duration)
        let clip = try await ClipExport.run(source, edit, to: output) { _ in }
        #expect((900...1_100).contains(clip.milliseconds))

        let exported = AVURLAsset(url: output)
        let video = try #require(try await exported.loadTracks(withMediaType: .video).first)
        let audio = try await exported.loadTracks(withMediaType: .audio)
        #expect(audio.isEmpty)
        #expect(try await video.load(.naturalSize) == CGSize(width: 1080, height: 1920))

        let cover = try await ClipExport.cover(source, edit, of: clip)
        #expect(cover.width == 1080 && cover.height == 1920)
        #expect(cover.clip == clip)
    }

    @Test @MainActor func aCancelledExportLeavesNoFile() async throws {
        let folder = try newFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appending(path: "input.mov")
        let output = folder.appending(path: "cancelled.mp4")
        try await writeTestClip(to: input, width: 320, height: 240, frames: 60)
        let source = try await ClipSource(input)
        let edit = ClipEdit(duration: source.duration)

        let box = ExportTaskBox()
        let task = Task {
            try await ClipExport.run(source, edit, to: output) { _ in box.task?.cancel() }
        }
        box.task = task
        await #expect(throws: (any Error).self) { _ = try await task.value }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func anExportThatFailsLeavesNoFile() async throws {
        let folder = try newFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appending(path: "input.mov")
        try await writeTestClip(to: input, width: 320, height: 240)
        let source = try await ClipSource(input)
        // The writer refuses a place that is taken, and only tidies up after itself.
        let output = folder.appending(path: "taken.mp4")
        try Data("half a video".utf8).write(to: output)
        await #expect(throws: (any Error).self) {
            _ = try await ClipExport.run(
                source, ClipEdit(duration: source.duration), to: output
            ) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test @MainActor func aClipThatWasTakenOutIsLeftAlone() async throws {
        let folder = try newFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appending(path: "input.mov")
        try await writeTestClip(to: input, width: 320, height: 240)
        let source = try await ClipSource(input)
        let pictures = SpacePictures()
        let clip = ComposeClip(source, ClipEdit(duration: source.duration), pictures: pictures)
        let before = clip.picture
        // The cover can have been read just before the file goes, so here the file cannot go.
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        let using = Task { try await clip.use(ClipEdit(duration: source.duration)) }
        await Task.yield()
        clip.discard()
        try await using.value
        #expect(clip.picture == before)
        try await Task.sleep(for: .milliseconds(300))
        if case .preparing = clip.state {} else { Issue.record("It was prepared after all") }
    }

    // iOS stops the encoder when someone leaves the app, and nobody should have to tap for that.
    @Test @MainActor func aClipThatFailedIsPreparedAgain() async throws {
        let folder = try newFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appending(path: "input.mov")
        try Data("not a video".utf8).write(to: input)
        let source = ClipSource(
            file: input, duration: 1, size: CGSize(width: 320, height: 240), origin: .zero,
            hasSound: false)
        let clip = ComposeClip(source, ClipEdit(duration: 1), pictures: SpacePictures())
        defer { clip.discard() }
        func settle() async throws {
            for _ in 0..<500 {
                if case .preparing = clip.state { try await Task.sleep(for: .milliseconds(10)) }
            }
        }
        clip.prepare()
        try await settle()
        guard case .failed(.failed) = clip.state else {
            Issue.record("A file that is no video was prepared")
            return
        }
        try FileManager.default.removeItem(at: input)
        try await writeTestClip(to: input, width: 320, height: 240)
        clip.prepareAgain()
        try await settle()
        #expect(clip.upload?.width == 320 && clip.upload?.height == 240)
        clip.prepareAgain()
        #expect(clip.upload != nil)
    }

    @Test @MainActor func aClipWithoutSoundHasNoSoundToTurnOn() async throws {
        let folder = try newFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let quiet = folder.appending(path: "quiet.mov")
        let loud = folder.appending(path: "loud.mov")
        try await writeTestClip(to: quiet, width: 320, height: 240)
        try await add(sound: 1, to: quiet, as: loud)
        let fake = FakeSpace()
        let model = try await openSpace(fake)
        for (file, hasSound) in [(quiet, false), (loud, true)] {
            #expect(try await ClipSource(file).hasSound == hasSound)
            fake.video = file
            let video = PostVideo()
            await video.play("photo/3/0", from: model)
            #expect(video.player != nil && video.hasSound == hasSound && video.isMuted)
            video.toggleSound()
            #expect(video.isMuted != hasSound)
            video.close()
        }
    }

    @Test func soundThatIsNotAACBecomesAACAndCanBeLeftOut() async throws {
        let folder = try newFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = folder.appending(path: "picture.mov")
        let input = folder.appending(path: "input.mov")
        try await writeTestClip(to: picture, width: 320, height: 240)
        try await add(sound: 1, to: picture, as: input)
        let source = try await ClipSource(input)
        var edit = ClipEdit(duration: source.duration)
        let loud = folder.appending(path: "loud.mp4")
        _ = try await ClipExport.run(source, edit, to: loud) { _ in }
        let track = try #require(
            try await AVURLAsset(url: loud).loadTracks(withMediaType: .audio).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        #expect(format.mediaSubType == .mpeg4AAC)

        edit.isMuted = true
        let quiet = folder.appending(path: "quiet.mp4")
        _ = try await ClipExport.run(source, edit, to: quiet) { _ in }
        #expect(try await AVURLAsset(url: quiet).loadTracks(withMediaType: .audio).isEmpty)
    }
}

private func newFolder() throws -> URL {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func add(sound seconds: Double, to picture: URL, as file: URL) async throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
    let count = AVAudioFrameCount(seconds * format.sampleRate)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
    buffer.frameLength = count
    let sound = picture.deletingPathExtension().appendingPathExtension("wav")
    do {
        let writer = try AVAudioFile(
            forWriting: sound,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            ])
        try writer.write(from: buffer)
    }
    let both = AVMutableComposition()
    for (source, type) in [(picture, AVMediaType.video), (sound, .audio)] {
        let asset = AVURLAsset(url: source)
        let track = try #require(try await asset.loadTracks(withMediaType: type).first)
        try both.addMutableTrack(withMediaType: type, preferredTrackID: 0)?
            .insertTimeRange(try await track.load(.timeRange), of: track, at: .zero)
    }
    let export = try #require(
        AVAssetExportSession(asset: both, presetName: AVAssetExportPresetPassthrough))
    export.outputURL = file
    export.outputFileType = .mov
    await export.export()
    try #require(export.status == .completed)
}

@MainActor
private final class ExportTaskBox {
    var task: Task<SpaceClip, any Error>?
}

func writeTestClip(
    to url: URL, width: Int, height: Int, frames: Int = 30,
    transform: CGAffineTransform = .identity
) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
    input.transform = transform
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    var buffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
        kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
    guard status == kCVReturnSuccess, let buffer else { throw ClipError.failed }
    for frame in 0..<frames {
        while !input.isReadyForMoreMediaData {
            try await Task.sleep(for: .milliseconds(5))
        }
        adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 30))
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: 30))
    await writer.finishWriting()
    guard writer.status == .completed else { throw ClipError.failed }
}
