import Foundation
import Photos

public struct AlbumQueryOptions: Sendable, Hashable {
    public let includeEmptyAlbums: Bool
    public let includeSmartAlbums: Bool
    public let includeDerivableSmartAlbums: Bool
    public let includeCloudSharedAlbums: Bool
    public let includeHiddenSmartAlbum: Bool
    public let includeAllBurstAssets: Bool

    public init(
        includeEmptyAlbums: Bool = false,
        includeSmartAlbums: Bool = true,
        includeDerivableSmartAlbums: Bool = false,
        includeCloudSharedAlbums: Bool = false,
        includeHiddenSmartAlbum: Bool = false,
        includeAllBurstAssets: Bool = true
    ) {
        self.includeEmptyAlbums = includeEmptyAlbums
        self.includeSmartAlbums = includeSmartAlbums
        self.includeDerivableSmartAlbums = includeDerivableSmartAlbums
        self.includeCloudSharedAlbums = includeCloudSharedAlbums
        self.includeHiddenSmartAlbum = includeHiddenSmartAlbum
        self.includeAllBurstAssets = includeAllBurstAssets
    }
}

public struct AssetQueryOptions: Sendable, Hashable {
    public let includeAllBurstAssets: Bool
    public let includeHiddenAssets: Bool
    public let includeCloudSharedAssets: Bool
    public let ascending: Bool

    public init(
        includeAllBurstAssets: Bool = true,
        includeHiddenAssets: Bool = false,
        includeCloudSharedAssets: Bool = false,
        ascending: Bool = false
    ) {
        self.includeAllBurstAssets = includeAllBurstAssets
        self.includeHiddenAssets = includeHiddenAssets
        self.includeCloudSharedAssets = includeCloudSharedAssets
        self.ascending = ascending
    }
}

public final class LibraryScanner: @unchecked Sendable {
    private let photoLibrary: PHPhotoLibrary
    private let permissions: MediaPermissionManager
    private let workQueue = DispatchQueue(
        label: "io.ente.devicemedia.scanner",
        qos: .utility
    )

    public init(
        photoLibrary: PHPhotoLibrary = .shared(),
        permissions: MediaPermissionManager
    ) {
        self.photoLibrary = photoLibrary
        self.permissions = permissions
    }

    public func fetchAlbums(options: AlbumQueryOptions = AlbumQueryOptions()) async throws
        -> [DeviceAlbum]
    {
        let revision = try permissions.requireReadAccess()
        return try await runCancellableOffMain(on: workQueue) { cancel in
            try cancel.throwIfCancelled()
            let collections = try self.collectAssetCollections(options: options, cancel: cancel)
            let fetchOptions = self.makeAssetFetchOptions(
                includeAllBurstAssets: options.includeAllBurstAssets,
                includeHiddenAssets: options.includeHiddenSmartAlbum,
                includeCloudSharedAssets: options.includeCloudSharedAlbums,
                ascending: false
            )
            var albums: [DeviceAlbum] = []
            albums.reserveCapacity(collections.count)
            for collection in collections {
                try cancel.throwIfCancelled()
                let assets = PHAsset.fetchAssets(in: collection, options: fetchOptions)
                if !options.includeEmptyAlbums && assets.firstObject == nil {
                    continue
                }
                let coverId = assets.firstObject?.localIdentifier
                let kind = DeviceAlbum.classifyKind(collection)
                albums.append(
                    DeviceAlbum(
                        localIdentifier: collection.localIdentifier,
                        title: collection.localizedTitle ?? "",
                        kind: kind,
                        assetCount: assets.count,
                        coverAssetIdentifier: coverId,
                        isCloudShared: collection.assetCollectionSubtype == .albumCloudShared,
                        startDate: collection.startDate,
                        endDate: collection.endDate
                    )
                )
            }
            try self.permissions.requireReadAccess(revision: revision)
            return albums
        }
    }

    public func fetchAlbumAssetIdentifiers(
        albumIdentifier: String,
        options: AlbumQueryOptions = AlbumQueryOptions()
    ) async throws -> Set<String> {
        let revision = try permissions.requireReadAccess()
        return try await runCancellableOffMain(on: workQueue) { cancel in
            try cancel.throwIfCancelled()
            guard
                let collection = PHAssetCollection.fetchAssetCollections(
                    withLocalIdentifiers: [albumIdentifier],
                    options: nil
                ).firstObject,
                self.matchesAlbumFilter(collection, options: options)
            else {
                try self.permissions.requireReadAccess(revision: revision)
                return []
            }
            let fetchOptions = self.makeAssetFetchOptions(
                includeAllBurstAssets: options.includeAllBurstAssets,
                includeHiddenAssets: options.includeHiddenSmartAlbum,
                includeCloudSharedAssets: options.includeCloudSharedAlbums,
                ascending: false
            )
            let assets = PHAsset.fetchAssets(in: collection, options: fetchOptions)
            let count = assets.count
            var ids: Set<String> = []
            ids.reserveCapacity(count)
            for start in stride(from: 0, to: count, by: 256) {
                try autoreleasepool {
                    try cancel.throwIfCancelled()
                    let end = min(start + 256, count)
                    for index in start..<end {
                        ids.insert(assets.object(at: index).localIdentifier)
                    }
                }
            }
            try self.permissions.requireReadAccess(revision: revision)
            return ids
        }
    }

    public func fetchAsset(
        localIdentifier: String,
        options: AssetQueryOptions = AssetQueryOptions()
    ) async throws -> DeviceAsset? {
        let mapped = try await fetchAssets(localIdentifiers: [localIdentifier], options: options)
        return mapped[localIdentifier]
    }

    public func fetchAssets(
        localIdentifiers: [String],
        options: AssetQueryOptions = AssetQueryOptions()
    ) async throws -> [String: DeviceAsset] {
        try await fetchByIdentifier(localIdentifiers, options: options) { DeviceAsset(asset: $0) }
    }

    public func fetchAssetDetails(
        localIdentifiers: [String],
        options: AssetQueryOptions = AssetQueryOptions()
    ) async throws -> [String: AssetDetails] {
        try await fetchByIdentifier(
            localIdentifiers, options: options, prefetchExtendedMetadata: true
        ) { AssetDetails(asset: $0) }
    }

    public func inspectResources(
        for localIdentifier: String,
        options: AssetQueryOptions = AssetQueryOptions()
    ) async throws -> AssetResourceSummary {
        let summaries = try await inspectResources(for: [localIdentifier], options: options)
        guard let summary = summaries[localIdentifier] else {
            throw DeviceMediaError.notVisible(localIdentifier: localIdentifier)
        }
        return summary
    }

    public func inspectResources(
        for localIdentifiers: [String],
        options: AssetQueryOptions = AssetQueryOptions()
    ) async throws -> [String: AssetResourceSummary] {
        try await fetchByIdentifier(localIdentifiers, options: options) { asset in
            AssetResourceSummary(
                asset: asset, resources: PHAssetResource.assetResources(for: asset))
        }
    }

    private func fetchByIdentifier<Value: Sendable>(
        _ localIdentifiers: [String],
        options: AssetQueryOptions,
        prefetchExtendedMetadata: Bool = false,
        transform: @escaping @Sendable (PHAsset) -> Value
    ) async throws -> [String: Value] {
        let revision = try permissions.requireReadAccess()
        let ids = Array(Set(localIdentifiers))
        var result: [String: Value] = [:]
        result.reserveCapacity(ids.count)
        let batchSize = 500
        for start in stride(from: 0, to: ids.count, by: batchSize) {
            try Task.checkCancellation()
            let batch = Array(ids[start..<min(start + batchSize, ids.count)])
            let page: [String: Value] = try await runCancellableOffMain(on: workQueue) { cancel in
                try self.permissions.requireReadAccess(revision: revision)
                let fetchOptions = self.makeIdFetchOptions(
                    includeAllBurstAssets: options.includeAllBurstAssets,
                    includeHiddenAssets: options.includeHiddenAssets,
                    includeCloudSharedAssets: options.includeCloudSharedAssets
                )
                #if compiler(>=6.4)
                    if #available(iOS 27.0, *) {
                        fetchOptions.prefetchAssetExtendedMetadata = prefetchExtendedMetadata
                    }
                #endif
                let assets = PHAsset.fetchAssets(withLocalIdentifiers: batch, options: fetchOptions)
                var values: [String: Value] = [:]
                values.reserveCapacity(assets.count)
                for index in 0..<assets.count {
                    try cancel.throwIfCancelled()
                    autoreleasepool {
                        let asset = assets.object(at: index)
                        if self.matchesAssetFilter(asset, options: options) {
                            values[asset.localIdentifier] = transform(asset)
                        }
                    }
                }
                return values
            }
            result.merge(page) { _, value in value }
        }
        try permissions.requireReadAccess(revision: revision)
        return result
    }

    @available(
        iOSApplicationExtension,
        unavailable,
        message:
            "Only the main app process may drive library scans and advance persisted checkpoints."
    )
    public func scanFull(
        options: LibraryScanOptions = LibraryScanOptions(),
        onAuthorizedAssetIdentifiers: (@Sendable (Set<String>) async throws -> Void)? = nil,
        onBatch: @escaping @Sendable (FullScanBatch) async throws -> Void
    ) async throws -> FullScanOutcome {
        let scanId = UUID()
        let startState = permissions.currentState()
        guard startState.permissions.readAccess.canRead else {
            return .accessLost(scanId: scanId, readAccess: startState.permissions.readAccess)
        }

        // Capture token before fetching so concurrent edits replay on the next incremental scan.
        let (tokenData, assetSnapshot) = try await runCancellableOffMain(on: workQueue) { cancel in
            try cancel.throwIfCancelled()
            let initialToken = self.photoLibrary.currentChangeToken
            let encodedToken = try LibraryScanCheckpoint.archiveToken(initialToken)
            let fetchOptions = self.makeAssetFetchOptions(
                includeAllBurstAssets: options.includeAllBurstAssets,
                includeHiddenAssets: options.includeHiddenAssets,
                includeCloudSharedAssets: options.includeCloudSharedAlbums,
                ascending: false
            )
            let result = SendableAssetFetchResult(PHAsset.fetchAssets(with: fetchOptions))
            return (encodedToken, result)
        }

        let assetCount = assetSnapshot.count
        if let onAuthorizedAssetIdentifiers {
            let ids = try await runCancellableOffMain(on: workQueue) { cancel in
                Set(try assetSnapshot.sliceIdentifiers(range: 0..<assetCount, cancel: cancel))
            }
            try Task.checkCancellation()
            let midState = permissions.currentState()
            guard midState.permissions.readAccess.canRead else {
                return .accessLost(scanId: scanId, readAccess: midState.permissions.readAccess)
            }
            guard midState.permissions.readAccess == startState.permissions.readAccess else {
                return .invalidated(scanId: scanId, reason: .permissionChangedMidScan)
            }
            if midState.visibilityRevision != startState.visibilityRevision {
                return .invalidated(scanId: scanId, reason: .visibilityChangedMidScan)
            }
            try await onAuthorizedAssetIdentifiers(ids)
        }
        var scannedAssets = 0

        for start in stride(from: 0, to: assetCount, by: options.batchSize) {
            try Task.checkCancellation()
            let end = min(start + options.batchSize, assetCount)
            let batch = try await runCancellableOffMain(on: workQueue) { cancel in
                try assetSnapshot.slice(range: start..<end, cancel: cancel)
            }
            if !batch.isEmpty {
                scannedAssets += batch.count
                try await onBatch(.assets(scanId: scanId, items: batch))
            }
        }

        var scannedAlbums = 0
        if options.includeAlbums {
            let albumQuery = Self.albumQueryOptions(for: options)
            let collections = try await runCancellableOffMain(on: workQueue) { cancel in
                try cancel.throwIfCancelled()
                return try self.collectAssetCollections(options: albumQuery, cancel: cancel)
                    .map(SendableAssetCollection.init)
            }

            for wrappedCollection in collections {
                try Task.checkCancellation()
                let (album, memberSnapshot) = try await runCancellableOffMain(on: workQueue) {
                    cancel in
                    try cancel.throwIfCancelled()
                    let fetchOptions = self.makeAssetFetchOptions(
                        includeAllBurstAssets: options.includeAllBurstAssets,
                        includeHiddenAssets: options.includeHiddenAssets,
                        includeCloudSharedAssets: options.includeCloudSharedAlbums,
                        ascending: false
                    )
                    let collection = wrappedCollection.collection
                    let members = PHAsset.fetchAssets(in: collection, options: fetchOptions)
                    let album = DeviceAlbum(
                        localIdentifier: collection.localIdentifier,
                        title: collection.localizedTitle ?? "",
                        kind: DeviceAlbum.classifyKind(collection),
                        assetCount: members.count,
                        coverAssetIdentifier: members.firstObject?.localIdentifier,
                        isCloudShared: collection.assetCollectionSubtype == .albumCloudShared,
                        startDate: collection.startDate,
                        endDate: collection.endDate
                    )
                    return (album, SendableAssetFetchResult(members))
                }

                scannedAlbums += 1
                try await onBatch(.albumBegin(scanId: scanId, album: album))
                let memberCount = memberSnapshot.count
                for start in stride(from: 0, to: memberCount, by: options.albumMemberChunkSize) {
                    try Task.checkCancellation()
                    let end = min(start + options.albumMemberChunkSize, memberCount)
                    let memberIds = try await runCancellableOffMain(on: workQueue) { cancel in
                        try memberSnapshot.sliceIdentifiers(range: start..<end, cancel: cancel)
                    }
                    if !memberIds.isEmpty {
                        try await onBatch(
                            .albumMembersChunk(
                                scanId: scanId,
                                albumIdentifier: album.localIdentifier,
                                assetIdentifiers: memberIds
                            )
                        )
                    }
                }
                try await onBatch(.albumEnd(scanId: scanId, albumIdentifier: album.localIdentifier))
            }
        }

        try Task.checkCancellation()
        let endState = permissions.currentState()
        guard endState.permissions.readAccess.canRead else {
            return .accessLost(scanId: scanId, readAccess: endState.permissions.readAccess)
        }
        guard endState.permissions.readAccess == startState.permissions.readAccess else {
            return .invalidated(scanId: scanId, reason: .permissionChangedMidScan)
        }
        if endState.visibilityRevision != startState.visibilityRevision {
            return .invalidated(scanId: scanId, reason: .visibilityChangedMidScan)
        }

        let checkpoint = LibraryScanCheckpoint(
            tokenData: tokenData,
            readAccess: endState.permissions.readAccess,
            includeAllBurstAssets: options.includeAllBurstAssets,
            includeHiddenAssets: options.includeHiddenAssets,
            includeAlbums: options.includeAlbums,
            includeCloudSharedAlbums: options.includeCloudSharedAlbums,
            includeDerivableSmartAlbums: options.includeDerivableSmartAlbums
        )
        let unseenPolicy: ScanUnseenPolicy =
            endState.permissions.readAccess == .full ? .markDeletedOrHidden : .markAccessLost
        return .completed(
            scanId: scanId,
            checkpoint: checkpoint,
            unseenPolicy: unseenPolicy,
            scannedAssetCount: scannedAssets,
            scannedAlbumCount: scannedAlbums
        )
    }

    @available(
        iOSApplicationExtension,
        unavailable,
        message:
            "Only the main app process may drive library scans and advance persisted checkpoints."
    )
    public func scanIncremental(
        since checkpoint: LibraryScanCheckpoint,
        options: LibraryScanOptions = LibraryScanOptions(),
        onBatch: @escaping @Sendable (IncrementalChangeBatch) async throws -> Void
    ) async throws -> IncrementalScanOutcome {
        let startState = permissions.currentState()
        guard startState.permissions.readAccess.canRead else {
            return .accessLost(readAccess: startState.permissions.readAccess)
        }
        // PhotoKit tokens can miss limited selection changes.
        guard startState.permissions.readAccess == .full else {
            return .requiresFullRescan(reason: .limitedAccessRequiresFullReconciliation)
        }
        guard checkpoint.readAccess == .full else {
            return .requiresFullRescan(reason: .scopeChanged)
        }
        guard checkpoint.matchesOptions(options) else {
            return .requiresFullRescan(reason: .optionsChanged)
        }

        let token: PHPersistentChangeToken
        do {
            token = try checkpoint.unarchiveToken()
        } catch {
            return .requiresFullRescan(reason: .invalidCheckpoint)
        }

        let changeCursor: SendablePersistentChangeCursor
        do {
            changeCursor = try await runCancellableOffMain(on: workQueue) { cancel in
                try cancel.throwIfCancelled()
                let result = try self.fetchPersistentChangeResult(since: token)
                return SendablePersistentChangeCursor(result)
            }
        } catch let rescanReason as RescanReasonError {
            return .requiresFullRescan(reason: rescanReason.reason)
        }

        var lastCommittedCheckpoint = checkpoint
        var batchCount = 0
        var sawAnyChange = false

        var pendingUpsertedAssets = Set<String>()
        var pendingDeletedAssets = Set<String>()
        var pendingUpsertedAlbums = Set<String>()
        var pendingDeletedAlbums = Set<String>()
        var pendingToken: PHPersistentChangeToken?

        func validateAccessUnchanged() throws -> AccessStateSnapshot {
            try Task.checkCancellation()
            let liveState = permissions.currentState()
            guard liveState.permissions.readAccess.canRead else {
                throw AccessLostSignal(readAccess: liveState.permissions.readAccess)
            }
            guard liveState.permissions.readAccess == startState.permissions.readAccess else {
                throw RescanReasonError(reason: .permissionChangedMidScan)
            }
            guard liveState.visibilityRevision == startState.visibilityRevision else {
                throw RescanReasonError(reason: .visibilityChangedMidScan)
            }
            return liveState
        }

        func flushPending() async throws {
            guard let tokenToCommit = pendingToken else { return }

            let upsertedIds = Array(pendingUpsertedAssets)
            let deletedIds = Array(pendingDeletedAssets)
            let candidateAlbumIds = options.includeAlbums ? Array(pendingUpsertedAlbums) : []
            let explicitDeletedAlbumIds = options.includeAlbums ? pendingDeletedAlbums : []

            let (matchingCollections, finalDeletedAlbums, nextTokenData) =
                try await runCancellableOffMain(on: workQueue) { cancel in
                    try cancel.throwIfCancelled()
                    var validCollections: [SendableAssetCollection] = []
                    var removedOrExcludedAlbums = explicitDeletedAlbumIds
                    if options.includeAlbums && !candidateAlbumIds.isEmpty {
                        let albumQuery = Self.albumQueryOptions(for: options)
                        let collectionResult = PHAssetCollection.fetchAssetCollections(
                            withLocalIdentifiers: candidateAlbumIds,
                            options: nil
                        )
                        var foundValidIds = Set<String>()
                        collectionResult.enumerateObjects { collection, _, stop in
                            if cancel.isCancelled {
                                stop.pointee = true
                                return
                            }
                            if self.matchesAlbumFilter(collection, options: albumQuery) {
                                foundValidIds.insert(collection.localIdentifier)
                                validCollections.append(SendableAssetCollection(collection))
                            }
                        }
                        try cancel.throwIfCancelled()
                        for id in candidateAlbumIds where !foundValidIds.contains(id) {
                            removedOrExcludedAlbums.insert(id)
                        }
                        removedOrExcludedAlbums.subtract(foundValidIds)
                    }
                    let encoded = try LibraryScanCheckpoint.archiveToken(tokenToCommit)
                    return (validCollections, Array(removedOrExcludedAlbums), encoded)
                }

            let nextCheckpoint = LibraryScanCheckpoint(
                tokenData: nextTokenData,
                readAccess: startState.permissions.readAccess,
                includeAllBurstAssets: options.includeAllBurstAssets,
                includeHiddenAssets: options.includeHiddenAssets,
                includeAlbums: options.includeAlbums,
                includeCloudSharedAlbums: options.includeCloudSharedAlbums,
                includeDerivableSmartAlbums: options.includeDerivableSmartAlbums
            )

            let assetQuery = AssetQueryOptions(
                includeAllBurstAssets: options.includeAllBurstAssets,
                includeHiddenAssets: options.includeHiddenAssets,
                includeCloudSharedAssets: options.includeCloudSharedAlbums,
                ascending: false
            )
            let step = options.batchSize
            var deliveredCheckpoint = false
            let hasTailWork =
                !deletedIds.isEmpty || !finalDeletedAlbums.isEmpty || !matchingCollections.isEmpty

            for start in stride(from: 0, to: upsertedIds.count, by: step) {
                try Task.checkCancellation()
                let end = min(start + step, upsertedIds.count)
                let isLastUpsert = end >= upsertedIds.count
                let idChunk = Array(upsertedIds[start..<end])
                let assets = try await runCancellableOffMain(on: workQueue) { cancel in
                    try self.fetchAssetsByIdsSync(idChunk, options: assetQuery, cancel: cancel)
                }
                _ = try validateAccessUnchanged()
                let chunkResolvedIds = Set(assets.map(\.localIdentifier))
                let unavailable = idChunk.filter { !chunkResolvedIds.contains($0) }
                let shouldCommit = isLastUpsert && !hasTailWork
                try await onBatch(
                    IncrementalChangeBatch(
                        upsertedAssets: assets,
                        deletedAssetIdentifiers: [],
                        unavailableAssetIdentifiers: unavailable,
                        albumEvents: [],
                        deletedAlbumIdentifiers: [],
                        checkpoint: shouldCommit ? nextCheckpoint : nil
                    )
                )
                batchCount += 1
                if shouldCommit { deliveredCheckpoint = true }
            }

            for start in stride(from: 0, to: deletedIds.count, by: step) {
                _ = try validateAccessUnchanged()
                let end = min(start + step, deletedIds.count)
                let isLastDelete = end >= deletedIds.count
                let delChunk = Array(deletedIds[start..<end])
                let attachAlbumDeletes = isLastDelete ? finalDeletedAlbums : []
                let shouldCommit = isLastDelete && matchingCollections.isEmpty
                try await onBatch(
                    IncrementalChangeBatch(
                        upsertedAssets: [],
                        deletedAssetIdentifiers: delChunk,
                        unavailableAssetIdentifiers: [],
                        albumEvents: [],
                        deletedAlbumIdentifiers: attachAlbumDeletes,
                        checkpoint: shouldCommit ? nextCheckpoint : nil
                    )
                )
                batchCount += 1
                if shouldCommit { deliveredCheckpoint = true }
            }

            if deletedIds.isEmpty && !finalDeletedAlbums.isEmpty {
                _ = try validateAccessUnchanged()
                let shouldCommit = matchingCollections.isEmpty
                try await onBatch(
                    IncrementalChangeBatch(
                        upsertedAssets: [],
                        deletedAssetIdentifiers: [],
                        unavailableAssetIdentifiers: [],
                        albumEvents: [],
                        deletedAlbumIdentifiers: finalDeletedAlbums,
                        checkpoint: shouldCommit ? nextCheckpoint : nil
                    )
                )
                batchCount += 1
                if shouldCommit { deliveredCheckpoint = true }
            }

            for (collectionIndex, wrappedCollection) in matchingCollections.enumerated() {
                try Task.checkCancellation()
                let isLastCollection = collectionIndex == matchingCollections.count - 1
                let (album, memberSnapshot) = try await runCancellableOffMain(on: workQueue) {
                    cancel in
                    try cancel.throwIfCancelled()
                    let fetchOptions = self.makeAssetFetchOptions(
                        includeAllBurstAssets: options.includeAllBurstAssets,
                        includeHiddenAssets: options.includeHiddenAssets,
                        includeCloudSharedAssets: options.includeCloudSharedAlbums,
                        ascending: false
                    )
                    let collection = wrappedCollection.collection
                    let members = PHAsset.fetchAssets(in: collection, options: fetchOptions)
                    let album = DeviceAlbum(
                        localIdentifier: collection.localIdentifier,
                        title: collection.localizedTitle ?? "",
                        kind: DeviceAlbum.classifyKind(collection),
                        assetCount: members.count,
                        coverAssetIdentifier: members.firstObject?.localIdentifier,
                        isCloudShared: collection.assetCollectionSubtype == .albumCloudShared,
                        startDate: collection.startDate,
                        endDate: collection.endDate
                    )
                    return (album, SendableAssetFetchResult(members))
                }
                _ = try validateAccessUnchanged()

                let memberCount = memberSnapshot.count
                if memberCount == 0 {
                    let shouldCommit = isLastCollection
                    try await onBatch(
                        IncrementalChangeBatch(
                            upsertedAssets: [],
                            deletedAssetIdentifiers: [],
                            unavailableAssetIdentifiers: [],
                            albumEvents: [
                                .albumBegin(album),
                                .albumEnd(albumIdentifier: album.localIdentifier),
                            ],
                            deletedAlbumIdentifiers: [],
                            checkpoint: shouldCommit ? nextCheckpoint : nil
                        )
                    )
                    batchCount += 1
                    if shouldCommit { deliveredCheckpoint = true }
                    continue
                }

                try await onBatch(
                    IncrementalChangeBatch(
                        upsertedAssets: [],
                        deletedAssetIdentifiers: [],
                        unavailableAssetIdentifiers: [],
                        albumEvents: [.albumBegin(album)],
                        deletedAlbumIdentifiers: [],
                        checkpoint: nil
                    )
                )
                batchCount += 1

                let memberStep = options.albumMemberChunkSize
                for start in stride(from: 0, to: memberCount, by: memberStep) {
                    try Task.checkCancellation()
                    let end = min(start + memberStep, memberCount)
                    let isLastChunk = end >= memberCount
                    let memberIds = try await runCancellableOffMain(on: workQueue) { cancel in
                        try memberSnapshot.sliceIdentifiers(range: start..<end, cancel: cancel)
                    }
                    _ = try validateAccessUnchanged()
                    var events: [IncrementalAlbumEvent] = []
                    if !memberIds.isEmpty {
                        events.append(
                            .albumMembersChunk(
                                albumIdentifier: album.localIdentifier,
                                assetIdentifiers: memberIds
                            )
                        )
                    }
                    if isLastChunk {
                        events.append(.albumEnd(albumIdentifier: album.localIdentifier))
                    }
                    let shouldCommit = isLastCollection && isLastChunk
                    try await onBatch(
                        IncrementalChangeBatch(
                            upsertedAssets: [],
                            deletedAssetIdentifiers: [],
                            unavailableAssetIdentifiers: [],
                            albumEvents: events,
                            deletedAlbumIdentifiers: [],
                            checkpoint: shouldCommit ? nextCheckpoint : nil
                        )
                    )
                    batchCount += 1
                    if shouldCommit { deliveredCheckpoint = true }
                }
            }

            if !deliveredCheckpoint {
                _ = try validateAccessUnchanged()
                try await onBatch(
                    IncrementalChangeBatch(
                        upsertedAssets: [],
                        deletedAssetIdentifiers: [],
                        unavailableAssetIdentifiers: [],
                        albumEvents: [],
                        deletedAlbumIdentifiers: [],
                        checkpoint: nextCheckpoint
                    )
                )
                batchCount += 1
            }

            lastCommittedCheckpoint = nextCheckpoint
            pendingUpsertedAssets.removeAll(keepingCapacity: true)
            pendingDeletedAssets.removeAll(keepingCapacity: true)
            pendingUpsertedAlbums.removeAll(keepingCapacity: true)
            pendingDeletedAlbums.removeAll(keepingCapacity: true)
            pendingToken = nil
        }

        do {
            while true {
                try Task.checkCancellation()
                let nextEntry: RawChangeEntry? = try await runCancellableOffMain(on: workQueue) {
                    cancel in
                    try cancel.throwIfCancelled()
                    return try changeCursor.nextEntry(includeAlbums: options.includeAlbums)
                }
                _ = try validateAccessUnchanged()
                guard let entry = nextEntry else { break }
                sawAnyChange = true

                for id in entry.insertedAssets {
                    pendingDeletedAssets.remove(id)
                    pendingUpsertedAssets.insert(id)
                }
                for id in entry.updatedAssets {
                    pendingDeletedAssets.remove(id)
                    pendingUpsertedAssets.insert(id)
                }
                for id in entry.deletedAssets {
                    pendingUpsertedAssets.remove(id)
                    pendingDeletedAssets.insert(id)
                }
                if options.includeAlbums {
                    for id in entry.insertedAlbums {
                        pendingDeletedAlbums.remove(id)
                        pendingUpsertedAlbums.insert(id)
                    }
                    for id in entry.updatedAlbums {
                        pendingDeletedAlbums.remove(id)
                        pendingUpsertedAlbums.insert(id)
                    }
                    for id in entry.deletedAlbums {
                        pendingUpsertedAlbums.remove(id)
                        pendingDeletedAlbums.insert(id)
                    }
                }
                pendingToken = entry.token

                let totalPending =
                    pendingUpsertedAssets.count + pendingDeletedAssets.count
                    + pendingUpsertedAlbums.count + pendingDeletedAlbums.count
                if totalPending >= options.batchSize {
                    try await flushPending()
                }
            }
            if !sawAnyChange {
                return .upToDate(checkpoint: checkpoint)
            }
            try await flushPending()
            _ = try validateAccessUnchanged()
        } catch let signal as AccessLostSignal {
            return .accessLost(readAccess: signal.readAccess)
        } catch let signal as RescanReasonError {
            return .requiresFullRescan(reason: signal.reason)
        }

        return .applied(checkpoint: lastCommittedCheckpoint, batchCount: batchCount)
    }

    public func reconcileAssetIdentifiers(
        _ localIdentifiers: [String],
        options: AssetQueryOptions = AssetQueryOptions()
    ) async throws -> AssetReconciliationResult {
        let state = permissions.currentState()
        let unique = Set(localIdentifiers)
        let presentAssets: [String: DeviceAsset]?
        do {
            presentAssets = try await fetchAssets(
                localIdentifiers: localIdentifiers, options: options
            )
        } catch DeviceMediaError.permissionDenied {
            presentAssets = nil
        } catch DeviceMediaError.cancelled
            where permissions.currentState().visibilityRevision != state.visibilityRevision
        {
            presentAssets = nil
        }
        try Task.checkCancellation()
        let endState = permissions.currentState()
        let accessTransitioned =
            !endState.permissions.canRead
            || endState.permissions.readAccess != state.permissions.readAccess
            || endState.visibilityRevision != state.visibilityRevision
        var entries: [String: AssetReconciliationState] = [:]
        entries.reserveCapacity(unique.count)
        for id in unique {
            guard let presentAssets, !accessTransitioned else {
                entries[id] = .accessLostOrUnselected
                continue
            }
            if let asset = presentAssets[id] {
                entries[id] = .present(asset)
            } else if endState.permissions.readAccess == .limited {
                entries[id] = .accessLostOrUnselected
            } else {
                entries[id] = .missingOrHidden
            }
        }
        return AssetReconciliationResult(
            readAccess: endState.permissions.readAccess,
            visibilityRevision: endState.visibilityRevision,
            entries: entries
        )
    }

    private struct AccessLostSignal: Error {
        let readAccess: MediaReadAccess
    }

    private func fetchPersistentChangeResult(
        since token: PHPersistentChangeToken
    ) throws -> PHPersistentChangeFetchResult {
        do {
            return try photoLibrary.fetchPersistentChanges(since: token)
        } catch {
            let nsError = error as NSError
            if nsError.domain == PHPhotosErrorDomain {
                if nsError.code == PHPhotosError.persistentChangeTokenExpired.rawValue {
                    throw RescanReasonError(reason: .tokenExpired)
                }
                if nsError.code == PHPhotosError.persistentChangeDetailsUnavailable.rawValue {
                    throw RescanReasonError(reason: .changeDetailsUnavailable)
                }
            }
            throw DeviceMediaError.map(error)
        }
    }

    private static func albumQueryOptions(for scanOptions: LibraryScanOptions) -> AlbumQueryOptions
    {
        AlbumQueryOptions(
            includeEmptyAlbums: true,
            includeSmartAlbums: true,
            includeDerivableSmartAlbums: scanOptions.includeDerivableSmartAlbums,
            includeCloudSharedAlbums: scanOptions.includeCloudSharedAlbums,
            includeHiddenSmartAlbum: scanOptions.includeHiddenAssets,
            includeAllBurstAssets: scanOptions.includeAllBurstAssets
        )
    }

    private func makeAssetFetchOptions(
        includeAllBurstAssets: Bool,
        includeHiddenAssets: Bool,
        includeCloudSharedAssets: Bool,
        ascending: Bool
    ) -> PHFetchOptions {
        let options = makeIdFetchOptions(
            includeAllBurstAssets: includeAllBurstAssets,
            includeHiddenAssets: includeHiddenAssets,
            includeCloudSharedAssets: includeCloudSharedAssets
        )
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: ascending)]
        options.predicate = NSPredicate(
            format: "mediaType == %d || mediaType == %d",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue
        )
        return options
    }

    private func makeIdFetchOptions(
        includeAllBurstAssets: Bool,
        includeHiddenAssets: Bool,
        includeCloudSharedAssets: Bool
    ) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeAllBurstAssets = includeAllBurstAssets
        options.includeHiddenAssets = includeHiddenAssets
        options.includeAssetSourceTypes =
            includeCloudSharedAssets ? [.typeUserLibrary, .typeCloudShared] : [.typeUserLibrary]
        return options
    }

    private func matchesAssetFilter(_ asset: PHAsset, options: AssetQueryOptions) -> Bool {
        guard asset.mediaType == .image || asset.mediaType == .video else { return false }
        if !options.includeHiddenAssets && asset.isHidden {
            return false
        }
        if !options.includeCloudSharedAssets && asset.sourceType.contains(.typeCloudShared) {
            return false
        }
        if !options.includeAllBurstAssets && asset.burstIdentifier != nil && !asset.representsBurst
        {
            return false
        }
        return true
    }

    private func matchesAlbumFilter(
        _ collection: PHAssetCollection,
        options: AlbumQueryOptions
    ) -> Bool {
        if !options.includeCloudSharedAlbums
            && collection.assetCollectionSubtype == .albumCloudShared
        {
            return false
        }
        if !options.includeHiddenSmartAlbum
            && collection.assetCollectionSubtype == .smartAlbumAllHidden
        {
            return false
        }
        let kind = DeviceAlbum.classifyKind(collection)
        if !options.includeSmartAlbums && collection.assetCollectionType == .smartAlbum {
            return false
        }
        if !options.includeDerivableSmartAlbums && kind.isDerivableSmartAlbum {
            return false
        }
        return true
    }

    private func fetchAssetsByIdsSync(
        _ ids: [String],
        options: AssetQueryOptions,
        cancel: DispatchCancellationFlag
    ) throws -> [DeviceAsset] {
        guard !ids.isEmpty else { return [] }
        return try autoreleasepool {
            try cancel.throwIfCancelled()
            let fetchOptions = makeIdFetchOptions(
                includeAllBurstAssets: options.includeAllBurstAssets,
                includeHiddenAssets: options.includeHiddenAssets,
                includeCloudSharedAssets: options.includeCloudSharedAssets
            )
            let result = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: fetchOptions)
            var items: [DeviceAsset] = []
            items.reserveCapacity(result.count)
            result.enumerateObjects { asset, _, stop in
                if cancel.isCancelled {
                    stop.pointee = true
                    return
                }
                if self.matchesAssetFilter(asset, options: options) {
                    items.append(DeviceAsset(asset: asset))
                }
            }
            try cancel.throwIfCancelled()
            return items
        }
    }

    private func collectAssetCollections(
        options: AlbumQueryOptions,
        cancel: DispatchCancellationFlag
    ) throws -> [PHAssetCollection] {
        var seen = Set<String>()
        var collections: [PHAssetCollection] = []

        func append(_ result: PHFetchResult<PHAssetCollection>) throws {
            try cancel.throwIfCancelled()
            result.enumerateObjects { collection, _, stop in
                if cancel.isCancelled {
                    stop.pointee = true
                    return
                }
                guard self.matchesAlbumFilter(collection, options: options) else { return }
                if seen.insert(collection.localIdentifier).inserted {
                    collections.append(collection)
                }
            }
            try cancel.throwIfCancelled()
        }

        if options.includeSmartAlbums {
            if options.includeHiddenSmartAlbum {
                try append(
                    PHAssetCollection.fetchAssetCollections(
                        with: .smartAlbum,
                        subtype: .smartAlbumAllHidden,
                        options: nil
                    )
                )
            }
            if options.includeDerivableSmartAlbums {
                try append(
                    PHAssetCollection.fetchAssetCollections(
                        with: .smartAlbum,
                        subtype: .any,
                        options: nil
                    )
                )
            }
        }
        try append(
            PHAssetCollection.fetchAssetCollections(
                with: .album,
                subtype: .any,
                options: nil
            )
        )
        return collections
    }
}

// DispatchQueue.async does not inherit task cancellation.
final class DispatchCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func markCancelled() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func throwIfCancelled() throws {
        if isCancelled {
            throw DeviceMediaError.cancelled
        }
    }
}

func runCancellableOffMain<T: Sendable>(
    on queue: DispatchQueue,
    _ block: @escaping @Sendable (DispatchCancellationFlag) throws -> T
) async throws -> T {
    let flag = DispatchCancellationFlag()
    if Task.isCancelled {
        flag.markCancelled()
        throw DeviceMediaError.cancelled
    }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<T, Error>) in
            queue.async {
                if flag.isCancelled {
                    continuation.resume(throwing: DeviceMediaError.cancelled)
                    return
                }
                do {
                    continuation.resume(returning: try block(flag))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    } onCancel: {
        flag.markCancelled()
    }
}

private struct RescanReasonError: Error {
    let reason: RescanReason
}

private struct RawChangeEntry: Sendable {
    let token: PHPersistentChangeToken
    let insertedAssets: Set<String>
    let updatedAssets: Set<String>
    let deletedAssets: Set<String>
    let insertedAlbums: Set<String>
    let updatedAlbums: Set<String>
    let deletedAlbums: Set<String>
}

private final class SendablePersistentChangeCursor: @unchecked Sendable {
    private var iterator: PHPersistentChangeFetchResult.Iterator

    init(_ result: PHPersistentChangeFetchResult) {
        self.iterator = result.makeIterator()
    }

    func nextEntry(includeAlbums: Bool) throws -> RawChangeEntry? {
        guard let change = iterator.next() else { return nil }
        let assetDetails: PHPersistentObjectChangeDetails
        let albumDetails: PHPersistentObjectChangeDetails?
        do {
            assetDetails = try change.changeDetails(for: .asset)
            albumDetails = includeAlbums ? try change.changeDetails(for: .assetCollection) : nil
        } catch {
            let nsError = error as NSError
            if nsError.domain == PHPhotosErrorDomain {
                if nsError.code == PHPhotosError.persistentChangeTokenExpired.rawValue {
                    throw RescanReasonError(reason: .tokenExpired)
                }
                if nsError.code == PHPhotosError.persistentChangeDetailsUnavailable.rawValue {
                    throw RescanReasonError(reason: .changeDetailsUnavailable)
                }
            }
            throw DeviceMediaError.map(error)
        }
        return RawChangeEntry(
            token: change.changeToken,
            insertedAssets: assetDetails.insertedLocalIdentifiers,
            updatedAssets: assetDetails.updatedLocalIdentifiers,
            deletedAssets: assetDetails.deletedLocalIdentifiers,
            insertedAlbums: albumDetails?.insertedLocalIdentifiers ?? [],
            updatedAlbums: albumDetails?.updatedLocalIdentifiers ?? [],
            deletedAlbums: albumDetails?.deletedLocalIdentifiers ?? []
        )
    }
}

private final class SendableAssetCollection: @unchecked Sendable {
    let collection: PHAssetCollection

    init(_ collection: PHAssetCollection) {
        self.collection = collection
    }
}

private final class SendableAssetFetchResult: @unchecked Sendable {
    private let result: PHFetchResult<PHAsset>

    init(_ result: PHFetchResult<PHAsset>) {
        self.result = result
    }

    var count: Int {
        result.count
    }

    func slice(range: Range<Int>, cancel: DispatchCancellationFlag) throws -> [DeviceAsset] {
        try autoreleasepool {
            try cancel.throwIfCancelled()
            let upper = min(range.upperBound, result.count)
            guard range.lowerBound < upper else { return [] }
            var items: [DeviceAsset] = []
            items.reserveCapacity(upper - range.lowerBound)
            for index in range.lowerBound..<upper {
                if index % 128 == 0 {
                    try cancel.throwIfCancelled()
                }
                items.append(DeviceAsset(asset: result.object(at: index)))
            }
            return items
        }
    }

    func sliceIdentifiers(range: Range<Int>, cancel: DispatchCancellationFlag) throws -> [String] {
        try autoreleasepool {
            try cancel.throwIfCancelled()
            let upper = min(range.upperBound, result.count)
            guard range.lowerBound < upper else { return [] }
            var ids: [String] = []
            ids.reserveCapacity(upper - range.lowerBound)
            for index in range.lowerBound..<upper {
                if index % 256 == 0 {
                    try cancel.throwIfCancelled()
                }
                ids.append(result.object(at: index).localIdentifier)
            }
            return ids
        }
    }
}
