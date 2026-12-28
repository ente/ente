import EnteDeviceMedia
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
    private var incoming: [Photo] = []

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
        guard access.canRead else { return }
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
        incoming = []
    }

    private func scan() async {
        incoming = []
        let first = photos.isEmpty
        do {
            let result = try await library.scanner.scanFull(
                options: LibraryScanOptions(includeAlbums: false)
            ) { batch in
                guard case .assets(_, let assets) = batch else { return }
                let page = assets.map(Photo.init)
                try await self.append(page, first: first)
            }
            try Task.checkCancellation()
            guard case .completed = result,
                library.permissions.currentVisibilityRevision() == revision
            else {
                refresh()
                return
            }
            if !first {
                if access == .limited {
                    let ids = Set(incoming.map(\.id))
                    if photos.contains(where: { !ids.contains($0.id) }) {
                        revision = library.permissions.markVisibilityChanged().visibilityRevision
                    }
                }
                photos = incoming
                incoming = []
            }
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
            incoming = []
            selection = nil
            failed = true
        }
    }

    private func append(_ page: [Photo], first: Bool) throws {
        try Task.checkCancellation()
        guard library.permissions.currentVisibilityRevision() == revision else {
            throw CancellationError()
        }
        if first {
            photos.append(contentsOf: page)
        } else {
            incoming.append(contentsOf: page)
        }
    }
}
