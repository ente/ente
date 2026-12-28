import EnteAccounts
import EnteDeviceMedia
import EnteLocalMediaUnstable
import Foundation

@MainActor
final class LocalGalleryModel: ObservableObject {
    @Published private(set) var readAccess: MediaReadAccess
    @Published private(set) var items: [VisibleAsset] = []
    @Published private(set) var albums: [DeviceAlbumSummary] = []
    @Published private(set) var isSyncing = false
    @Published private(set) var lastSync: IosSyncMetrics?
    @Published private(set) var errorMessage: String?

    let library: DeviceMediaLibrary
    private var store: RustLocalGalleryStore?
    private var syncEngine: IosLocalGallerySync?
    private var nextCursor: TimelineCursor?
    private var lastObservedVisibilityRevision: UInt64
    private var syncRequested = false
    private var needsQuarantine = false
    private var syncTask: Task<Void, Never>?
    private var activeScan: Task<IosSyncMetrics, Error>?
    private var observerTask: Task<Void, Never>?

    init(library: DeviceMediaLibrary = .shared) {
        self.library = library
        let initial = library.permissions.currentState()
        self.readAccess = initial.permissions.readAccess
        self.lastObservedVisibilityRevision = initial.visibilityRevision
        reopenStore()
    }

    deinit {
        observerTask?.cancel()
    }

    private func startObserving() {
        guard observerTask == nil else { return }
        let changes = library.observer.changes()
        observerTask = Task { [weak self] in
            for await _ in changes {
                guard let self, !Task.isCancelled else { break }
                scheduleSync(library.permissions.currentState())
            }
        }
    }

    func handleForegroundResume() {
        scheduleSync(library.refreshOnForegroundResume())
    }

    func requestAccessAndSync() async {
        _ = await library.permissions.requestReadWritePermission()
        await syncNow()
    }

    func openSettings() async {
        _ = await library.permissions.openAppSettings()
    }

    func syncNow() async {
        scheduleSync(library.permissions.currentState())
        await syncTask?.value
    }

    private func scheduleSync(_ state: AccessStateSnapshot) {
        let access = state.permissions.readAccess
        let changed = state.visibilityRevision != lastObservedVisibilityRevision
        readAccess = access
        lastObservedVisibilityRevision = state.visibilityRevision

        if access.canRead {
            startObserving()
        } else {
            observerTask?.cancel()
            observerTask = nil
        }

        if !access.canRead || (access == .limited && changed) {
            activeScan?.cancel()
            needsQuarantine = true
            items = []
            albums = []
            nextCursor = nil
            library.clearCaches()
        }

        syncRequested = true
        guard syncTask == nil else { return }
        syncTask = Task { await drainSyncRequests() }
    }

    private func drainSyncRequests() async {
        defer { syncTask = nil }
        if syncEngine == nil { reopenStore() }
        guard let syncEngine else { return }
        isSyncing = true
        defer { isSyncing = false }

        while syncRequested {
            syncRequested = false
            errorMessage = nil
            let full = needsQuarantine
            do {
                if full {
                    needsQuarantine = false
                    _ = try await syncEngine.handlePermissionNarrowedOrRevoked()
                }
                guard readAccess.canRead, !needsQuarantine else { continue }
                let revision = lastObservedVisibilityRevision
                let scan = Task { try await syncEngine.sync(forceFull: full) }
                activeScan = scan
                let result = await scan.result
                activeScan = nil
                let current = library.permissions.currentState()
                if current.visibilityRevision != lastObservedVisibilityRevision {
                    scheduleSync(current)
                }
                guard !scan.isCancelled, revision == current.visibilityRevision else { continue }
                lastSync = try result.get()
                reloadVisiblePage()
            } catch {
                needsQuarantine = needsQuarantine || full
                errorMessage = String(describing: error)
            }
        }
    }

    func loadMoreIfNeeded(currentItem: VisibleAsset) {
        guard let last = items.last, last.sourceId == currentItem.sourceId,
            let cursor = nextCursor, let store
        else { return }
        do {
            let page = try store.queryVisiblePage(scopeKey: nil, cursor: cursor, limit: 120)
            items.append(contentsOf: page.items)
            nextCursor = page.nextCursor
        } catch {
            errorMessage = String(describing: error)
        }
    }

    func isAssetStillVisible(_ asset: VisibleAsset) -> Bool {
        guard let store, readAccess.canRead,
            library.permissions.currentState().visibilityRevision == lastObservedVisibilityRevision
        else { return false }
        return
            (try? store.checkAssetVisible(
                sourceId: asset.sourceId, expectedVisibilityEpoch: asset.visibilityEpoch
            )) ?? false
    }

    private func reopenStore() {
        do {
            let opened = try LocalGalleryRoots.openLocalGalleryStore()
            self.store = opened
            self.syncEngine = IosLocalGallerySync(store: opened, library: library)
        } catch {
            self.errorMessage = String(describing: error)
        }
    }

    private func reloadVisiblePage() {
        guard let store else { return }
        do {
            let page = try store.queryVisiblePage(scopeKey: nil, cursor: nil, limit: 120)
            items = page.items
            nextCursor = page.nextCursor
            albums = try store.listAlbums(scopeKey: nil)
        } catch {
            errorMessage = String(describing: error)
        }
    }
}
