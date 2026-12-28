import EnteDeviceMedia
import EnteLocalMediaUnstable
import Foundation

struct Photo: Identifiable, Sendable, Hashable {
    let id: String
    let revision: String
    let date: Date?
    let isFavorite: Bool
    let videoDuration: Duration?

    init(_ asset: DeviceAsset) {
        id = asset.localIdentifier
        revision = asset.revisionStamp
        date = asset.creationDate
        isFavorite = asset.isFavorite
        videoDuration = asset.mediaType == .video ? .seconds(asset.durationSeconds) : nil
    }

    init?(_ asset: VisibleAsset) {
        guard case .photoKit(let localId) = asset.locator, let stamp = asset.revisionStamp
        else { return nil }
        id = localId
        revision = stamp
        date = asset.captureTimeUs.map { Date(timeIntervalSince1970: Double($0) / 1_000_000.0) }
        isFavorite = asset.isFavorite
        videoDuration = asset.mediaType == .video ? .milliseconds(asset.durationMs ?? 0) : nil
    }
}

@MainActor
final class LocalGalleryModel: ObservableObject {
    let library = DeviceMediaLibrary()
    @Published private(set) var photos: [Photo] = []
    @Published private(set) var access: MediaReadAccess
    @Published private(set) var loading = false
    @Published private(set) var failed = false
    @Published var selection: Photo?
    private var worker: Task<Void, Never>?
    private var active = false
    private var pending = false
    @Published private(set) var revision: UInt64

    init() {
        let state = library.permissions.currentState()
        access = state.permissions.readAccess
        revision = state.visibilityRevision
    }

    func start() {
        active = true
        library.refreshOnForegroundResume()
        refresh()
    }

    func stop() {
        active = false
        library.permissions.markVisibilityChanged()
        clear()
    }

    func refresh() {
        guard active else { return }
        let state = library.permissions.currentState()
        if revision != state.visibilityRevision {
            revision = state.visibilityRevision
            access = state.permissions.readAccess
            clear()
        }
        guard access != .notDetermined else { return }
        pending = true
        guard worker == nil else { return }
        loading = true
        worker = Task {
            while pending {
                pending = false
                failed = false
                await scan()
                guard !Task.isCancelled else { return }
            }
            worker = nil
            loading = false
        }
    }

    private func clear() {
        worker?.cancel()
        worker = nil
        pending = false
        loading = false
        failed = false
        selection = nil
        photos = []
    }

    private func scan() async {
        let first = photos.isEmpty
        do {
            let updated = try await LocalGallerySync.shared.reconcile(
                library: library, revision: revision
            ) { items in
                if first { try await self.append(items.map(Photo.init)) }
            }
            try Task.checkCancellation()
            guard library.permissions.currentVisibilityRevision() == revision else {
                refresh()
                return
            }
            if access == .limited && !photos.isEmpty {
                let ids = Set(updated.map(\.id))
                if photos.contains(where: { !ids.contains($0.id) }) {
                    revision = library.permissions.markVisibilityChanged().visibilityRevision
                }
            }
            photos = updated
            if let selection {
                self.selection = photos.first { $0.id == selection.id }
            }
        } catch {
            guard !Task.isCancelled else { return }
            if library.permissions.currentVisibilityRevision() != revision {
                refresh()
                return
            }
            photos = []
            selection = nil
            failed = true
        }
    }

    private func append(_ page: [Photo]) throws {
        try Task.checkCancellation()
        guard library.permissions.currentVisibilityRevision() == revision else {
            throw CancellationError()
        }
        photos.append(contentsOf: page)
    }
}
