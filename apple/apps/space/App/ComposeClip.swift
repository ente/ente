import Foundation
import Observation

@MainActor
@Observable
final class ComposeClip {
    enum State {
        case preparing
        case ready(SpaceUpload)
        case failed(ClipError)
    }

    let source: ClipSource
    private(set) var edit: ClipEdit
    private(set) var picture = UUID().uuidString
    private(set) var state = State.preparing
    // On its own, because it changes with every frame and `state` decides what the composer shows.
    private(set) var progress = 0.0
    @ObservationIgnored private let pictures: SpacePictures
    @ObservationIgnored private var exported: (edit: ClipEdit, clip: SpaceClip)?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var isDiscarded = false
    // One export at a time, however many clips a post has.
    private static var latest: Task<Void, Never>?

    init(_ source: ClipSource, _ edit: ClipEdit, pictures: SpacePictures) {
        self.source = source
        self.edit = edit
        self.pictures = pictures
    }

    var upload: SpaceUpload? {
        if case .ready(let upload) = state { upload } else { nil }
    }

    // The cover shows at once, taken from the source. The posted one comes from the export.
    func use(_ edit: ClipEdit) async throws {
        work?.cancel()
        state = .preparing
        defer { prepare() }
        let still = try await source.still(at: edit.cover)
        guard !isDiscarded else { return }
        pictures.release([picture])
        picture = UUID().uuidString
        pictures.hold(still, as: picture)
        self.edit = edit
    }

    // iOS stops the encoder when someone leaves the app.
    func prepareAgain() {
        if case .failed(.failed) = state { prepare() }
    }

    func prepare() {
        guard !isDiscarded else { return }
        state = .preparing
        progress = 0
        let edit = edit
        let before = [work, Self.latest]
        work?.cancel()
        work = Task {
            for task in before { await task?.value }
            guard !Task.isCancelled else { return }
            do {
                let clip = try await export(edit)
                let cover = try await ClipExport.cover(source, edit, of: clip)
                try Task.checkCancellation()
                state = .ready(cover)
            } catch {
                if !Task.isCancelled { state = .failed(error as? ClipError ?? .failed) }
            }
        }
        Self.latest = work
    }

    private func export(_ edit: ClipEdit) async throws -> SpaceClip {
        if let exported, exported.edit.exportsTheSame(as: edit) { return exported.clip }
        if let old = exported?.clip.file { try? FileManager.default.removeItem(at: old) }
        exported = nil
        let clip = try await ClipExport.run(source, edit, to: SpaceVideos.newFile()) {
            [weak self] in
            if case .preparing = self?.state, self?.edit == edit { self?.progress = $0 }
        }
        exported = (edit, clip)
        return clip
    }

    func discard() {
        isDiscarded = true
        work?.cancel()
        pictures.release([picture])
        Task {
            await work?.value
            for file in [source.file, exported?.clip.file].compactMap(\.self) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
