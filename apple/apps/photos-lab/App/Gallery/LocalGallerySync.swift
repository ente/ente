import EnteDeviceMedia
import EnteLocalMediaUnstable
import Foundation

struct GalleryCollections: Sendable {
    let albums: [Album]
    let kinds: [Album]
}

actor LocalGallerySync {
    static let shared = LocalGallerySync()

    private var store: RustLocalGalleryStore?
    private var inFlight: Task<[Photo], Error>?

    func reconcile(
        library: DeviceMediaLibrary, revision: UInt64,
        onAuthorizedIDs: (@Sendable (Set<String>) async throws -> Void)? = nil,
        onBatch: @escaping @Sendable ([DeviceAsset]) async throws -> Void
    ) async throws -> [Photo] {
        // Account screens share one database. A cancelled scan must finish before the next begins.
        let previous = inFlight
        let task = Task {
            if let previous { _ = await previous.result }
            try Task.checkCancellation()
            let scan = GalleryScan(
                store: try openStore(), library: library, revision: revision)
            return try await scan.run(onAuthorizedIDs: onAuthorizedIDs, onBatch: onBatch)
        }
        inFlight = task
        defer { if inFlight == task { inFlight = nil } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func collections(for photos: [Photo]) throws -> GalleryCollections {
        try Task.checkCancellation()
        let rows = try openStore().listAlbums(scopeKey: GalleryScan.scopeKey)
        let coverIDs = Set(rows.compactMap(\.coverSourceId))
        var covers: [Int64: Photo] = [:]
        for photo in photos {
            if let id = photo.sourceID, coverIDs.contains(id) { covers[id] = photo }
        }
        let albums = rows.compactMap { row -> Album? in
            guard row.visibleCount > 0, let cover = row.coverSourceId.flatMap({ covers[$0] })
            else { return nil }
            return Album(
                filter: .album(row.albumKey), title: row.title, count: Int(row.visibleCount),
                cover: cover)
        }
        return GalleryCollections(albums: albums, kinds: Self.mediaKinds(from: photos))
    }

    private static func mediaKinds(from photos: [Photo]) -> [Album] {
        MediaKind.allCases.compactMap { kind in
            var count = 0
            for photo in photos where kind.matches(photo) { count += 1 }
            guard count > 0 else { return nil }
            return Album(
                filter: .kind(kind), title: Strings.mediaKind(kind), count: count, cover: nil)
        }
    }

    private func openStore() throws -> RustLocalGalleryStore {
        if let store { return store }
        let store = try LocalGalleryRoots.openLocalGalleryStore()
        self.store = store
        return store
    }
}

private struct GalleryScan: Sendable {
    let store: RustLocalGalleryStore
    let library: DeviceMediaLibrary
    let revision: UInt64

    static let scopeKey = "ios:photo_library"
    private let options = LibraryScanOptions()

    func run(
        onAuthorizedIDs: (@Sendable (Set<String>) async throws -> Void)?,
        onBatch: @escaping @Sendable ([DeviceAsset]) async throws -> Void
    ) async throws -> [Photo] {
        let access = try checkVisibility()
        let scope = try store.scopeState(scopeKey: Self.scopeKey)
        let needsQuarantine =
            scope.map {
                $0.visibilityEpoch == 1 || $0.checkpointBlob != nil || $0.activeScanId != nil
            }
        if access != .full, needsQuarantine ?? (access == .limited) {
            _ = try store.notifyPermissionNarrowed(
                scopeKey: Self.scopeKey, sourceKind: .photoKit, nowUs: nowEpochMicros())
        }
        _ = await library.staging.reclaimPriorRunsOnce()
        guard access.canRead else { return [] }
        try checkVisibility()

        var appliedChanges = false
        if access == .full, scope?.activeScanId == nil, let blob = scope?.checkpointBlob,
            let checkpoint = try? LibraryScanCheckpoint.decode(from: blob),
            checkpoint.readAccess == .full, checkpoint.matchesOptions(options)
        {
            appliedChanges = try await scanIncremental(since: checkpoint)
        }
        if !appliedChanges {
            try checkVisibility()
            try await scanFull(onAuthorizedIDs: onAuthorizedIDs, onBatch: onBatch)
        }
        try checkVisibility()
        let page = try store.queryVisiblePage(scopeKey: Self.scopeKey, cursor: nil, limit: .max)
        return page.items.compactMap(Photo.init)
    }

    @discardableResult
    private func checkVisibility() throws -> MediaReadAccess {
        try Task.checkCancellation()
        let state = library.permissions.currentState()
        guard state.visibilityRevision == revision else {
            throw CancellationError()
        }
        return state.permissions.readAccess
    }

    private func begin(_ kind: ScanKind) throws -> ScanTicket {
        try store.beginScan(
            scopeKey: Self.scopeKey, sourceKind: .photoKit, scanId: UUID().uuidString,
            kind: kind, mediaStoreVersion: nil, nowUs: nowEpochMicros())
    }

    private func scanIncremental(since checkpoint: LibraryScanCheckpoint) async throws -> Bool {
        let ticket = try begin(.incremental)
        let outcome = try await library.scanner.scanIncremental(
            since: checkpoint, options: options
        ) { batch in
            try checkVisibility()
            let mapped = IosIncrementalBatch(
                upsertedAssets: batch.upsertedAssets.map { $0.toLocalScannedAsset() },
                deletedAssetIds: batch.deletedAssetIdentifiers,
                unavailableAssetIds: batch.unavailableAssetIdentifiers,
                albumEvents: batch.albumEvents.map { $0.toLocalIosAlbumEvent() },
                deletedAlbumKeys: batch.deletedAlbumIdentifiers
            )
            _ = try store.applyIosIncrementalBatch(ticket: ticket, batch: mapped)
        }
        try Task.checkCancellation()
        switch outcome {
        case .applied(let latest, _), .upToDate(let latest):
            try checkVisibility()
            _ = try store.completeScan(
                ticket: ticket,
                outcome: .incrementalApplied(
                    checkpointBlob: try latest.encoded(), mediaStoreVersion: nil,
                    completedAtUs: nowEpochMicros()))
            return true
        case .requiresFullRescan:
            try checkVisibility()
            _ = try store.completeScan(
                ticket: ticket,
                outcome: .invalidatedTransient(
                    volumeOffline: false, completedAtUs: nowEpochMicros()))
            return false
        case .accessLost:
            try invalidate(ticket)
        }
    }

    private func scanFull(
        onAuthorizedIDs: (@Sendable (Set<String>) async throws -> Void)?,
        onBatch: @escaping @Sendable ([DeviceAsset]) async throws -> Void
    ) async throws {
        let ticket = try begin(.full)
        let onAuthorized: (@Sendable (Set<String>) async throws -> Void)? =
            onAuthorizedIDs.map { callback in
                { @Sendable ids in
                    try checkVisibility()
                    try await callback(ids)
                }
            }
        let outcome = try await library.scanner.scanFull(
            options: options, onAuthorizedAssetIdentifiers: onAuthorized
        ) { batch in
            try checkVisibility()
            switch batch {
            case .assets(_, let items):
                let mapped = items.map { $0.toLocalScannedAsset() }
                _ = try store.applyAssetBatch(ticket: ticket, assets: mapped)
                try await onBatch(items)
            case .albumBegin(_, let album):
                try store.applyIosAlbumEvent(
                    ticket: ticket, event: .albumBegin(album: album.toLocalScannedAlbum()))
            case .albumMembersChunk(_, let albumId, let memberIds):
                try store.applyIosAlbumEvent(
                    ticket: ticket,
                    event: .albumMembersChunk(albumKey: albumId, iosLocalIds: memberIds))
            case .albumEnd(_, let albumId):
                try store.applyIosAlbumEvent(ticket: ticket, event: .albumEnd(albumKey: albumId))
            }
        }
        try Task.checkCancellation()
        guard case .completed(_, let checkpoint, let unseen, _, _) = outcome else {
            try invalidate(ticket)
        }
        try checkVisibility()
        _ = try store.completeScan(
            ticket: ticket,
            outcome: .fullCompleted(
                checkpointBlob: try checkpoint.encoded(),
                unseenPolicy: unseen == .markDeletedOrHidden
                    ? .markDeletedOrHidden : .markAccessLost,
                mediaStoreVersion: nil, androidAlbums: [], completedAtUs: nowEpochMicros()))
    }

    private func invalidate(_ ticket: ScanTicket) throws -> Never {
        _ = try store.completeScan(
            ticket: ticket,
            outcome: .invalidatedPermissionOrVisibility(completedAtUs: nowEpochMicros()))
        throw CancellationError()
    }
}

private func nowEpochMicros() -> Int64 {
    Int64((Date().timeIntervalSince1970 * 1_000_000.0).rounded())
}

private func dateToEpochMicros(_ date: Date?) -> Int64? {
    guard let date else { return nil }
    let micros = date.timeIntervalSince1970 * 1_000_000.0
    guard micros.isFinite else { return nil }
    return Int64(micros.rounded())
}

extension DeviceMediaType {
    var localMediaType: MediaType {
        switch self {
        case .image: return .image
        case .video: return .video
        case .livePhoto: return .livePhoto
        case .other: return .other
        }
    }
}

private extension DeviceAssetSourceType {
    var localSourceTypeCode: Int64 {
        switch self {
        case .userLibrary: return 1
        case .cloudShared: return 2
        case .iTunesSynced: return 4
        case .unknown: return 0
        }
    }
}

private extension EnteDeviceMedia.PlaybackStyle {
    var localPlaybackStyle: EnteLocalMediaUnstable.PlaybackStyle {
        switch self {
        case .image: return .image
        case .imageAnimated: return .imageAnimated
        case .livePhoto: return .livePhoto
        case .video: return .video
        case .videoLooping: return .videoLooping
        case .unsupported: return .unsupported
        }
    }
}

private extension DeviceAsset {
    func toLocalScannedAsset() -> ScannedAsset {
        let captureUs = dateToEpochMicros(creationDate)
        let modifiedUs = dateToEpochMicros(modificationDate)
        let addedUs = dateToEpochMicros(addedDate)

        let durationMs: Int64? =
            durationSeconds > 0 ? Int64((durationSeconds * 1_000.0).rounded()) : nil

        return ScannedAsset(
            locator: .photoKit(localId: localIdentifier),
            mediaType: mediaType.localMediaType,
            subtypesMask: Int64(subtypes.rawValue),
            playbackStyle: playbackStyle?.localPlaybackStyle ?? .unknown,
            sourceType: sourceType.localSourceTypeCode,
            isIcloudShared: sourceType == .cloudShared,
            isHidden: isHidden,
            isFavorite: isFavorite,
            isDrm: false,
            captureTimeUs: captureUs,
            modifiedAtUs: modifiedUs,
            addedAtUs: addedUs,
            pixelW: pixelWidth > 0 ? Int32(pixelWidth) : nil,
            pixelH: pixelHeight > 0 ? Int32(pixelHeight) : nil,
            orientation: nil,
            durationMs: durationMs,
            captureFpsMilli: nil,
            relativePath: nil,
            mimeType: nil,
            documentId: nil,
            originalDocumentId: nil,
            instanceId: nil,
            revisionStamp: revisionStamp,
            generationModified: nil,
            burstId: burstIdentifier,
            representsBurst: representsBurst,
            hasAdjustments: hasAdjustments,
            displayName: nil,
            sizeBytes: nil,
            cloudId: nil,
            availability: .available
        )
    }
}

private extension DeviceAlbum {
    func toLocalScannedAlbum() -> ScannedAlbum {
        ScannedAlbum(
            albumKey: localIdentifier,
            sourceKind: .photoKit,
            title: title,
            albumKind: kind.rawValue,
            relativePath: nil,
            bucketId: nil,
            isCloudShared: isCloudShared
        )
    }
}

private extension IncrementalAlbumEvent {
    func toLocalIosAlbumEvent() -> IosAlbumEvent {
        switch self {
        case .albumBegin(let album):
            return .albumBegin(album: album.toLocalScannedAlbum())
        case .albumMembersChunk(let albumIdentifier, let assetIdentifiers):
            return .albumMembersChunk(albumKey: albumIdentifier, iosLocalIds: assetIdentifiers)
        case .albumEnd(let albumIdentifier):
            return .albumEnd(albumKey: albumIdentifier)
        }
    }
}
