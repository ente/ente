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
    private var needsVisibilityBump = false
    private var revision: UInt64

    init() {
        let state = library.permissions.currentState()
        access = state.permissions.readAccess
        revision = state.visibilityRevision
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
            worker?.cancel()
            worker = nil
            pending = false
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
        let revision = self.revision
        let stream = photos.isEmpty && access == .full
        var priorLimitedIDs: Set<String> = []
        if access == .limited {
            priorLimitedIDs = Set(photos.map(\.id))
            if let selection { priorLimitedIDs.insert(selection.id) }
        }
        let onAuthorizedIDs: (@Sendable (Set<String>) async throws -> Void)? =
            priorLimitedIDs.isEmpty
            ? nil
            : { @Sendable ids in
                try await self.reconcileLimited(authorizedIDs: ids, expectedRevision: revision)
            }
        do {
            let updated = try await LocalGallerySync.shared.reconcile(
                library: library, revision: revision, onAuthorizedIDs: onAuthorizedIDs
            ) { items in
                if stream { try await self.append(items.map(Photo.init)) }
            }
            try Task.checkCancellation()
            guard library.permissions.currentVisibilityRevision() == revision else {
                refresh()
                return
            }
            let removed =
                needsVisibilityBump
                || (!priorLimitedIDs.isEmpty
                    && !priorLimitedIDs.isSubset(of: updated.lazy.map(\.id)))
            if removed {
                needsVisibilityBump = false
                let next = library.permissions.markVisibilityChanged()
                guard next.permissions.readAccess == access else {
                    refresh()
                    return
                }
                self.revision = next.visibilityRevision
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
            if access == .limited || needsVisibilityBump {
                needsVisibilityBump = false
                let next = library.permissions.markVisibilityChanged()
                self.revision = next.visibilityRevision
                access = next.permissions.readAccess
            }
            photos = []
            selection = nil
            failed = true
        }
    }

    private func reconcileLimited(authorizedIDs: Set<String>, expectedRevision: UInt64) throws {
        try Task.checkCancellation()
        guard library.permissions.currentVisibilityRevision() == expectedRevision else {
            throw CancellationError()
        }
        let removedPhotos = photos.contains { !authorizedIDs.contains($0.id) }
        let removedSelection = selection.map { !authorizedIDs.contains($0.id) } ?? false
        guard removedPhotos || removedSelection else { return }
        photos.removeAll { !authorizedIDs.contains($0.id) }
        if removedSelection { selection = nil }
        library.clearCaches()
        needsVisibilityBump = true
    }

    private func append(_ page: [Photo]) throws {
        try Task.checkCancellation()
        guard library.permissions.currentVisibilityRevision() == revision else {
            throw CancellationError()
        }
        photos.append(contentsOf: page)
    }
}
