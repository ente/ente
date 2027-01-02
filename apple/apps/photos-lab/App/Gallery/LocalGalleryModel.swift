import Combine
import EnteDeviceMedia
import EnteLocalMediaUnstable
import UIKit

@MainActor
final class LocalGalleryModel: ObservableObject {
    enum Status { case ask, denied, restricted, reading, nothingSelected, empty, failed, ready }

    enum VisibilityEvent {
        case cleared
        case narrowed(authorizedIDs: Set<Photo.ID>)
    }

    let library = DeviceMediaLibrary()
    @Published private(set) var access: MediaReadAccess
    @Published private(set) var months: [Month] = []
    @Published private(set) var collections: GalleryCollections?
    @Published private(set) var found: Int?
    @Published private(set) var loading: Bool
    @Published private(set) var failed = false
    @Published private(set) var syncGeneration: UInt64 = 0
    let downloads = CurrentValueSubject<[Photo.ID: Double], Never>([:])
    let visibilityEvents = PassthroughSubject<VisibilityEvent, Never>()

    private let views = NSHashTable<PhotoView>.weakObjects()
    private var photos: [Photo] = []
    private var photosByID: [Photo.ID: Photo] = [:]
    private var worker: Task<Void, Never>?
    private var scanID: UInt64 = 0
    private var active = false
    private var pending = false
    private var needsVisibilityBump = false
    private var revision: UInt64
    private var downloading: [Int: (photo: Photo.ID, fraction: Double?)] = [:]
    private var downloadsStarted = 0

    var isActive: Bool { active }
    var currentEpoch: UInt64 { revision }

    init() {
        let state = library.permissions.currentState()
        access = state.permissions.readAccess
        revision = state.visibilityRevision
        loading = state.permissions.readAccess.canRead
    }

    var status: Status {
        switch access {
        case .notDetermined: .ask
        case .denied: .denied
        case .restricted: .restricted
        case .limited, .full:
            !months.isEmpty
                ? .ready
                : failed
                    ? .failed
                    : loading || !active ? .reading : access == .limited ? .nothingSelected : .empty
        }
    }

    func register(_ view: PhotoView) {
        views.add(view)
    }

    private func clearViews() {
        for view in views.allObjects {
            view.clear()
        }
    }

    private func prune(to authorizedIDs: Set<Photo.ID>) {
        for view in views.allObjects {
            if let id = view.photo?.id {
                if !authorizedIDs.contains(id) { view.clear() }
            } else if view.image != nil {
                view.clear()
            }
        }
        visibilityEvents.send(.narrowed(authorizedIDs: authorizedIDs))
    }

    func start() {
        let resuming = !active
        active = true
        if resuming {
            library.refreshOnForegroundResume()
        }
        refresh()
    }

    func stop() {
        active = false
        needsVisibilityBump = false
        library.permissions.markVisibilityChanged()
        clear()
    }

    func requestAccess() async {
        _ = await library.permissions.requestReadWritePermission()
        refresh()
    }

    func selectMore(from presenter: UIViewController?) async {
        guard let presenter else { return }
        _ = await library.permissions.presentLimitedLibraryPicker(from: presenter)
        refresh()
    }

    func openSettings() async {
        _ = await library.permissions.openAppSettings()
    }

    func refresh() {
        guard active else { return }
        if needsVisibilityBump {
            needsVisibilityBump = false
            _ = library.permissions.markVisibilityChanged()
        }
        let state = library.permissions.currentState()
        let previousAccess = access
        let newAccess = state.permissions.readAccess
        let revisionChanged = revision != state.visibilityRevision
        revision = state.visibilityRevision
        access = newAccess

        let lostAccess = !newAccess.canRead || (previousAccess == .full && newAccess == .limited)
        if lostAccess {
            clear()
        } else if revisionChanged || newAccess == .limited {
            cancelWorker()
        }
        guard access != .notDetermined else {
            loading = false
            return
        }
        pending = true
        guard worker == nil else { return }
        if !loading { loading = true }
        worker = Task {
            while pending, !Task.isCancelled {
                pending = false
                failed = false
                await scan()
            }
            guard !Task.isCancelled else { return }
            worker = nil
            loading = false
        }
    }

    private func cancelWorker() {
        scanID &+= 1
        worker?.cancel()
        worker = nil
        pending = false
    }

    private func clear() {
        cancelWorker()
        loading = false
        failed = false
        clearContent()
    }

    private func clearContent() {
        found = nil
        downloading = [:]
        downloads.value = [:]
        clearViews()
        visibilityEvents.send(.cleared)
        photos = []
        photosByID = [:]
        months = []
        collections = nil
        syncGeneration &+= 1
    }

    private func scan() async {
        scanID &+= 1
        let currentScan = scanID
        let revision = self.revision
        let stream = photos.isEmpty && access == .full
        let buffer = StreamBuffer()
        defer {
            if scanID == currentScan { found = nil }
        }
        var priorLimitedIDs: Set<String> = []
        if access == .limited {
            priorLimitedIDs = Set(photos.map(\.id))
        }
        let onAuthorizedIDs: (@Sendable (Set<String>) async throws -> Void)? =
            priorLimitedIDs.isEmpty
            ? nil
            : { @Sendable ids in
                try await self.reconcileLimited(
                    authorizedIDs: ids, expectedRevision: revision, scanID: currentScan)
            }
        do {
            let reconciled = try await LocalGallerySync.shared.reconcile(
                library: library, revision: revision, onAuthorizedIDs: onAuthorizedIDs
            ) { items in
                guard stream else { return }
                try await self.append(
                    items.map { Photo($0, epoch: revision) }, buffer: buffer,
                    expectedRevision: revision, scanID: currentScan)
            }
            try Task.checkCancellation()
            guard active, scanID == currentScan,
                library.permissions.currentVisibilityRevision() == revision
            else {
                if active, scanID == currentScan { refresh() }
                return
            }
            let removed =
                needsVisibilityBump
                || (!priorLimitedIDs.isEmpty
                    && !priorLimitedIDs.isSubset(of: reconciled.lazy.map(\.id)))
            if removed {
                needsVisibilityBump = false
                let next = library.permissions.markVisibilityChanged()
                guard next.permissions.readAccess == access else {
                    refresh()
                    return
                }
                self.revision = next.visibilityRevision
                prune(to: Set(reconciled.map(\.id)))
            }
            let updated = reconciled.map { $0.withEpoch(self.revision) }
            let grouped = Month.group(updated)
            if grouped != months {
                let lookup = Dictionary(updated.map { ($0.id, $0) }) { first, _ in first }
                let removedIDs =
                    access == .full && photosByID.keys.contains(where: { lookup[$0] == nil })
                photos = updated
                photosByID = lookup
                if removedIDs { prune(to: Set(lookup.keys)) }
                collections = nil
                months = grouped
            }
            syncGeneration &+= 1
        } catch {
            guard !Task.isCancelled, active, scanID == currentScan else { return }
            let latest = library.permissions.currentState()
            if latest.visibilityRevision != revision || latest.permissions.readAccess != access {
                clearContent()
                refresh()
                return
            }
            if access == .limited || needsVisibilityBump {
                needsVisibilityBump = false
                let next = library.permissions.markVisibilityChanged()
                self.revision = next.visibilityRevision
                let previousAccess = access
                access = next.permissions.readAccess
                clearContent()
                if access != previousAccess || pending {
                    refresh()
                    return
                }
                failed = true
                return
            }
            clearContent()
            if !pending { failed = true }
        }
    }

    func loadCollections() async throws {
        guard active, !loading, status == .ready else { return }
        let generation = syncGeneration
        let expectedRevision = revision
        let result = try await LocalGallerySync.shared.collections(for: photos)
        try Task.checkCancellation()
        guard active, !loading, generation == syncGeneration,
            library.permissions.currentVisibilityRevision() == expectedRevision
        else { return }
        collections = result
    }

    private func reconcileLimited(
        authorizedIDs: Set<String>, expectedRevision: UInt64, scanID currentScan: UInt64
    ) throws {
        try Task.checkCancellation()
        guard active, scanID == currentScan,
            library.permissions.currentVisibilityRevision() == expectedRevision
        else {
            throw CancellationError()
        }
        guard photos.contains(where: { !authorizedIDs.contains($0.id) }) else { return }
        library.clearCaches()
        needsVisibilityBump = true
        photos.removeAll { !authorizedIDs.contains($0.id) }
        photosByID = Dictionary(photos.map { ($0.id, $0) }) { first, _ in first }
        prune(to: authorizedIDs)
        months = Month.group(photos)
        collections = nil
        syncGeneration &+= 1
    }

    private func append(
        _ page: [Photo], buffer: StreamBuffer, expectedRevision: UInt64, scanID currentScan: UInt64
    ) throws {
        try Task.checkCancellation()
        guard active, scanID == currentScan,
            library.permissions.currentVisibilityRevision() == expectedRevision
        else {
            throw CancellationError()
        }
        buffer.photos.append(contentsOf: page)
        found = buffer.photos.count
        guard buffer.photos.count >= buffer.nextPublish else { return }
        buffer.nextPublish = max(buffer.photos.count * 2, 600)
        photos = buffer.photos
        photosByID = Dictionary(buffer.photos.map { ($0.id, $0) }) { first, _ in first }
        months = Month.group(buffer.photos)
    }

    func months(in album: Album) async -> [Month]? {
        guard active, access.canRead else { return nil }
        let expectedRevision = revision
        switch album.filter {
        case .kind(let kind):
            return Month.group(photos.filter { kind.matches($0) })
        case .album(let albumID):
            do {
                let memberIDs = try await library.scanner.fetchAlbumAssetIdentifiers(
                    albumIdentifier: albumID)
                try Task.checkCancellation()
                guard active, revision == expectedRevision,
                    library.permissions.currentVisibilityRevision() == expectedRevision
                else { return nil }
                return Month.group(photos.filter { memberIDs.contains($0.id) })
            } catch {
                return nil
            }
        }
    }

    func inMemory(_ photo: Photo) -> (image: UIImage, pixels: Int)? {
        guard active, photo.epoch == currentEpoch,
            photosByID[photo.id]?.revision == photo.revision
        else { return nil }
        let opened = PhotoSize.opened(photo)
        let candidates =
            PhotoSize.rungs.contains(opened) ? PhotoSize.rungs : [opened] + PhotoSize.rungs
        guard
            let hit = library.thumbnails.bestCachedThumbnail(
                localIdentifier: photo.id, revisionStamp: photo.revision,
                candidatePixelSizes: candidates, contentMode: .aspectFill)
        else { return nil }
        return (hit.image, hit.pixelSize)
    }

    func image(_ photo: Photo, pixels: Int, network: Bool, first: Bool) async throws
        -> ThumbnailResult?
    {
        let expectedRevision = revision
        guard isStillVisible(photo, expectedRevision: expectedRevision, exactRevision: true) else {
            return nil
        }
        let size = CGSize(width: pixels, height: pixels)
        func load(_ policy: MediaNetworkPolicy) async throws -> ThumbnailResult {
            try await library.thumbnails.loadThumbnail(
                localIdentifier: photo.id, revisionStamp: photo.revision,
                targetPixelSize: size, contentMode: .aspectFill,
                networkPolicy: policy, workload: .interactive)
        }
        let result =
            network && first
            ? try await download(photo, load)
            : try await load(network ? .allowNetwork() : .localOnly)
        return isStillVisible(photo, expectedRevision: expectedRevision, exactRevision: true)
            ? result : nil
    }

    private func download<Media>(
        _ photo: Photo, _ load: (MediaNetworkPolicy) async throws -> Media
    ) async rethrows -> Media {
        downloadsStarted += 1
        let token = downloadsStarted
        downloading[token] = (photo.id, nil)
        defer {
            downloading[token] = nil
            publishDownload(of: photo.id)
        }
        return try await load(
            .allowNetwork { [weak self] fraction in
                Task { @MainActor in
                    guard let self, self.active, self.downloading[token] != nil else { return }
                    self.downloading[token]?.fraction = fraction
                    self.publishDownload(of: photo.id)
                }
            })
    }

    private func publishDownload(of photo: Photo.ID) {
        let slowest = downloading.values.filter { $0.photo == photo }.compactMap(\.fraction).min()
        if downloads.value[photo] != slowest { downloads.value[photo] = slowest }
    }

    func video(_ photo: Photo) async throws -> ViewerVideoAsset? {
        try await loadMedia(photo) { policy in
            try await library.thumbnails.loadViewerVideo(
                localIdentifier: photo.id, networkPolicy: policy)
        }
    }

    func livePhoto(_ photo: Photo) async throws -> ViewerLivePhoto? {
        try await loadMedia(photo) { policy in
            try await library.thumbnails.loadViewerLivePhoto(
                localIdentifier: photo.id,
                targetPixelSize: CGSize(width: PhotoSize.full, height: PhotoSize.full),
                contentMode: .aspectFill, networkPolicy: policy)
        }
    }

    func imageData(_ photo: Photo) async throws -> Data? {
        try await loadMedia(photo) { policy in
            try await library.thumbnails.loadDisplayImageData(
                localIdentifier: photo.id, networkPolicy: policy
            ).data
        }
    }

    private func loadMedia<Media>(
        _ photo: Photo, _ load: (MediaNetworkPolicy) async throws -> Media
    ) async throws -> Media? {
        let expectedRevision = revision
        guard isStillVisible(photo, expectedRevision: expectedRevision, exactRevision: false) else {
            return nil
        }
        let result = try await download(photo, load)
        return isStillVisible(photo, expectedRevision: expectedRevision, exactRevision: false)
            ? result : nil
    }

    private func isStillVisible(
        _ photo: Photo, expectedRevision: UInt64, exactRevision: Bool
    ) -> Bool {
        guard active, access.canRead,
            revision == expectedRevision,
            photo.epoch == currentEpoch,
            library.permissions.currentVisibilityRevision() == expectedRevision,
            let current = photosByID[photo.id]
        else { return false }
        return exactRevision
            ? current.revision == photo.revision : current.isContentEquivalent(to: photo)
    }

    func setFavorite(_ favorite: Bool, _ photos: [Photo]) async -> Bool {
        let expectedRevision = revision
        guard !photos.isEmpty,
            photos.allSatisfy({
                isStillVisible($0, expectedRevision: expectedRevision, exactRevision: false)
            })
        else { return false }
        let outcome = try? await library.mutations.setFavorite(
            favorite, forLocalIdentifiers: photos.map(\.id))
        return outcome.map { $0.updatedIdentifiers.count == photos.count } ?? false
    }

    func delete(_ photos: [Photo]) async -> DeletionBatchOutcome? {
        let expectedRevision = revision
        guard !photos.isEmpty,
            photos.allSatisfy({
                isStillVisible($0, expectedRevision: expectedRevision, exactRevision: false)
            })
        else { return nil }
        return try? await library.mutations.deleteAssetsManually(
            localIdentifiers: photos.map(\.id))
    }

    func export(_ photos: [Photo]) async throws -> [AssetLease] {
        let expectedRevision = revision
        guard active, !photos.isEmpty else { throw CancellationError() }
        var leases: [AssetLease] = []
        do {
            for photo in photos {
                guard
                    isStillVisible(photo, expectedRevision: expectedRevision, exactRevision: false)
                else {
                    throw CancellationError()
                }
                leases.append(
                    try await library.acquisition.acquireToLease(
                        localIdentifier: photo.id,
                        options: ExportRequestOptions(
                            includePairedLiveVideo: false, networkPolicy: .allowNetwork())))
            }
            guard
                photos.allSatisfy({
                    isStillVisible($0, expectedRevision: expectedRevision, exactRevision: false)
                })
            else {
                throw CancellationError()
            }
            return leases
        } catch {
            leases.forEach { $0.release() }
            throw error
        }
    }
}

@MainActor
private final class StreamBuffer {
    var photos: [Photo] = []
    var nextPublish = 1
}
