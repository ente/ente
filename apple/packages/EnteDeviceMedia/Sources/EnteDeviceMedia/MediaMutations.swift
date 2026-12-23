import Foundation
import Photos

public struct DeletionBatchOutcome: Sendable, Hashable {
    public let deletedIdentifiers: [String]
    public let missingIdentifiers: [String]
    public let skippedNotDeletableIdentifiers: [String]
    public let remainingIdentifiers: [String]
    public let wasCancelled: Bool
    public let failedBatchError: DeviceMediaError?

    public init(
        deletedIdentifiers: [String],
        missingIdentifiers: [String],
        skippedNotDeletableIdentifiers: [String],
        remainingIdentifiers: [String] = [],
        wasCancelled: Bool,
        failedBatchError: DeviceMediaError? = nil
    ) {
        self.deletedIdentifiers = deletedIdentifiers
        self.missingIdentifiers = missingIdentifiers
        self.skippedNotDeletableIdentifiers = skippedNotDeletableIdentifiers
        self.remainingIdentifiers = remainingIdentifiers
        self.wasCancelled = wasCancelled
        self.failedBatchError = failedBatchError
    }
}

public struct AssetPropertyMutationOutcome: Sendable, Hashable {
    public let updatedIdentifiers: [String]
    public let missingIdentifiers: [String]
    public let skippedNotEditableIdentifiers: [String]

    public init(
        updatedIdentifiers: [String],
        missingIdentifiers: [String],
        skippedNotEditableIdentifiers: [String]
    ) {
        self.updatedIdentifiers = updatedIdentifiers
        self.missingIdentifiers = missingIdentifiers
        self.skippedNotEditableIdentifiers = skippedNotEditableIdentifiers
    }
}

public final class MediaMutations: @unchecked Sendable {
    private static let fetchChunkSize = 1_000

    private let photoLibrary: PHPhotoLibrary
    private let permissions: MediaPermissionManager
    private let saver: MediaSaver
    private let workQueue = DispatchQueue(
        label: "io.ente.devicemedia.mutations",
        qos: .userInitiated
    )

    public init(
        photoLibrary: PHPhotoLibrary = .shared(),
        permissions: MediaPermissionManager
    ) {
        self.photoLibrary = photoLibrary
        self.permissions = permissions
        self.saver = MediaSaver(photoLibrary: photoLibrary)
    }

    public func savePhoto(_ request: SaveAssetRequest) async throws -> SavedAssetResult {
        try await saver.saveSingleResource(
            request: request,
            resourceType: .photo,
            canAddOverride: { self.permissions.currentPermissions().canAdd },
            resolveAlbum: { await self.resolveTargetAlbum(identifier: $0) },
            readbackAsset: { await self.readbackAssetIfAllowed(localIdentifier: $0) }
        )
    }

    public func saveVideo(_ request: SaveAssetRequest) async throws -> SavedAssetResult {
        try await saver.saveSingleResource(
            request: request,
            resourceType: .video,
            canAddOverride: { self.permissions.currentPermissions().canAdd },
            resolveAlbum: { await self.resolveTargetAlbum(identifier: $0) },
            readbackAsset: { await self.readbackAssetIfAllowed(localIdentifier: $0) }
        )
    }

    public func saveLivePhoto(_ request: SaveLivePhotoRequest) async throws -> SavedAssetResult {
        try await saver.saveLivePhoto(
            request: request,
            canAddOverride: { self.permissions.currentPermissions().canAdd },
            resolveAlbum: { await self.resolveTargetAlbum(identifier: $0) },
            readbackAsset: { await self.readbackAssetIfAllowed(localIdentifier: $0) }
        )
    }

    public func deleteAssetsManually(
        localIdentifiers: [String]
    ) async throws -> DeletionBatchOutcome {
        let access = permissions.currentPermissions().readAccess
        guard access.canRead else {
            throw DeviceMediaError.permissionDenied(readAccess: access)
        }
        let uniqueIds = Array(Set(localIdentifiers))
        guard !uniqueIds.isEmpty else {
            return DeletionBatchOutcome(
                deletedIdentifiers: [],
                missingIdentifiers: [],
                skippedNotDeletableIdentifiers: [],
                wasCancelled: false
            )
        }

        let prepared = try await runCancellableOffMain(on: workQueue) {
            cancel -> ([SendableDeletionAsset], [String], [String], [String]) in
            let fetchOptions = PHFetchOptions()
            fetchOptions.includeAllBurstAssets = true
            var foundById: [String: PHAsset] = [:]
            foundById.reserveCapacity(uniqueIds.count)
            for start in stride(from: 0, to: uniqueIds.count, by: Self.fetchChunkSize) {
                try cancel.throwIfCancelled()
                let end = min(start + Self.fetchChunkSize, uniqueIds.count)
                let chunk = Array(uniqueIds[start..<end])
                let fetched = PHAsset.fetchAssets(
                    withLocalIdentifiers: chunk,
                    options: fetchOptions
                )
                fetched.enumerateObjects { asset, _, _ in
                    foundById[asset.localIdentifier] = asset
                }
            }
            try cancel.throwIfCancelled()
            var deletableAssets: [SendableDeletionAsset] = []
            var deletableIds: [String] = []
            var missingIds: [String] = []
            var skippedIds: [String] = []
            for id in uniqueIds {
                guard let asset = foundById[id] else {
                    missingIds.append(id)
                    continue
                }
                if asset.canPerform(.delete) && !asset.sourceType.contains(.typeCloudShared) {
                    deletableAssets.append(SendableDeletionAsset(asset))
                    deletableIds.append(id)
                } else {
                    skippedIds.append(id)
                }
            }
            return (deletableAssets, deletableIds, missingIds, skippedIds)
        }

        guard !prepared.0.isEmpty else {
            return DeletionBatchOutcome(
                deletedIdentifiers: [],
                missingIdentifiers: prepared.2,
                skippedNotDeletableIdentifiers: prepared.3,
                wasCancelled: false
            )
        }

        let assetsToDelete = prepared.0.map(\.asset)
        do {
            try await photoLibrary.commitChanges {
                PHAssetChangeRequest.deleteAssets(assetsToDelete as NSArray)
            }
            return DeletionBatchOutcome(
                deletedIdentifiers: prepared.1,
                missingIdentifiers: prepared.2,
                skippedNotDeletableIdentifiers: prepared.3,
                wasCancelled: false
            )
        } catch {
            let mapped = DeviceMediaError.map(error)
            return DeletionBatchOutcome(
                deletedIdentifiers: [],
                missingIdentifiers: prepared.2,
                skippedNotDeletableIdentifiers: prepared.3,
                remainingIdentifiers: prepared.1,
                wasCancelled: mapped == .cancelled,
                failedBatchError: mapped == .cancelled ? nil : mapped
            )
        }
    }

    public func createAlbum(title: String) async throws -> String {
        let access = permissions.currentPermissions().readAccess
        guard access.canRead else {
            throw DeviceMediaError.permissionDenied(readAccess: access)
        }
        let placeholderBox = LockedValue<String?>(nil)
        do {
            try await photoLibrary.commitChanges {
                let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(
                    withTitle: title
                )
                placeholderBox.set(request.placeholderForCreatedAssetCollection.localIdentifier)
            }
        } catch {
            throw DeviceMediaError.map(error)
        }
        guard let albumId = placeholderBox.get() else {
            throw DeviceMediaError.osError(
                domain: PHPhotosErrorDomain,
                code: PHPhotosError.internalError.rawValue,
                message: "PhotoKit created album without returning a localIdentifier"
            )
        }
        return albumId
    }

    public func addAssets(
        localIdentifiers: [String],
        toAlbum albumIdentifier: String
    ) async throws -> AssetPropertyMutationOutcome {
        let access = permissions.currentPermissions().readAccess
        guard access.canRead else {
            throw DeviceMediaError.permissionDenied(readAccess: access)
        }
        let uniqueIds = Array(Set(localIdentifiers))
        guard !uniqueIds.isEmpty else {
            return AssetPropertyMutationOutcome(
                updatedIdentifiers: [],
                missingIdentifiers: [],
                skippedNotEditableIdentifiers: []
            )
        }
        let (targetAlbum, placement) = await resolveTargetAlbum(identifier: albumIdentifier)
        guard let targetAlbum else {
            if placement == .albumNotEditable {
                throw DeviceMediaError.mutationNotSupported(
                    reason: "Album does not permit adding assets"
                )
            }
            throw DeviceMediaError.notVisible(localIdentifier: albumIdentifier)
        }

        let fetched = await runOnWorkQueue { () -> ([SendableDeletionAsset], [String], [String]) in
            let fetchOptions = PHFetchOptions()
            fetchOptions.includeAllBurstAssets = true
            let result = PHAsset.fetchAssets(
                withLocalIdentifiers: uniqueIds,
                options: fetchOptions
            )
            var foundById: [String: PHAsset] = [:]
            result.enumerateObjects { asset, _, _ in
                foundById[asset.localIdentifier] = asset
            }
            var assets: [SendableDeletionAsset] = []
            var foundIds: [String] = []
            var missingIds: [String] = []
            for id in uniqueIds {
                if let asset = foundById[id] {
                    assets.append(SendableDeletionAsset(asset))
                    foundIds.append(id)
                } else {
                    missingIds.append(id)
                }
            }
            return (assets, foundIds, missingIds)
        }

        guard !fetched.0.isEmpty else {
            return AssetPropertyMutationOutcome(
                updatedIdentifiers: [],
                missingIdentifiers: fetched.2,
                skippedNotEditableIdentifiers: []
            )
        }

        let rawAssets = fetched.0.map(\.asset)
        let added = LockedValue(false)
        do {
            try await photoLibrary.commitChanges {
                guard let change = PHAssetCollectionChangeRequest(for: targetAlbum.collection)
                else { return }
                change.addAssets(rawAssets as NSArray)
                added.set(true)
            }
        } catch {
            throw DeviceMediaError.map(error)
        }
        guard added.get() else {
            throw DeviceMediaError.mutationNotSupported(
                reason: "Album does not permit adding assets")
        }
        return AssetPropertyMutationOutcome(
            updatedIdentifiers: fetched.1,
            missingIdentifiers: fetched.2,
            skippedNotEditableIdentifiers: []
        )
    }

    public func setFavorite(
        _ isFavorite: Bool,
        forLocalIdentifiers ids: [String]
    ) async throws -> AssetPropertyMutationOutcome {
        let access = permissions.currentPermissions().readAccess
        guard access.canRead else {
            throw DeviceMediaError.permissionDenied(readAccess: access)
        }
        let uniqueIds = Array(Set(ids))
        guard !uniqueIds.isEmpty else {
            return AssetPropertyMutationOutcome(
                updatedIdentifiers: [],
                missingIdentifiers: [],
                skippedNotEditableIdentifiers: []
            )
        }

        let partitioned = await runOnWorkQueue {
            () -> ([SendableDeletionAsset], [String], [String], [String]) in
            let fetchOptions = PHFetchOptions()
            fetchOptions.includeAllBurstAssets = true
            let fetched = PHAsset.fetchAssets(
                withLocalIdentifiers: uniqueIds,
                options: fetchOptions
            )
            var foundById: [String: PHAsset] = [:]
            fetched.enumerateObjects { asset, _, _ in
                foundById[asset.localIdentifier] = asset
            }
            var editable: [SendableDeletionAsset] = []
            var editableIds: [String] = []
            var missingIds: [String] = []
            var skippedIds: [String] = []
            for id in uniqueIds {
                guard let asset = foundById[id] else {
                    missingIds.append(id)
                    continue
                }
                if asset.canPerform(.properties) {
                    editable.append(SendableDeletionAsset(asset))
                    editableIds.append(id)
                } else {
                    skippedIds.append(id)
                }
            }
            return (editable, editableIds, missingIds, skippedIds)
        }

        guard !partitioned.0.isEmpty else {
            return AssetPropertyMutationOutcome(
                updatedIdentifiers: [],
                missingIdentifiers: partitioned.2,
                skippedNotEditableIdentifiers: partitioned.3
            )
        }

        let toUpdate = partitioned.0.map(\.asset)
        do {
            try await photoLibrary.commitChanges {
                for asset in toUpdate {
                    let request = PHAssetChangeRequest(for: asset)
                    request.isFavorite = isFavorite
                }
            }
        } catch {
            throw DeviceMediaError.map(error)
        }
        return AssetPropertyMutationOutcome(
            updatedIdentifiers: partitioned.1,
            missingIdentifiers: partitioned.2,
            skippedNotEditableIdentifiers: partitioned.3
        )
    }

    private func resolveTargetAlbum(
        identifier: String?
    ) async -> (SendableAlbumCollection?, AlbumPlacementOutcome) {
        guard let identifier else {
            return (nil, .notRequested)
        }
        guard permissions.currentPermissions().canRead else {
            return (nil, .skippedUnderAddOnly)
        }
        return await runOnWorkQueue {
            guard
                let collection = PHAssetCollection.fetchAssetCollections(
                    withLocalIdentifiers: [identifier],
                    options: nil
                ).firstObject
            else {
                return (nil, .albumNotFound)
            }
            guard collection.canPerform(.addContent) else {
                return (nil, .albumNotEditable)
            }
            return (SendableAlbumCollection(collection), .added(albumIdentifier: identifier))
        }
    }

    private func readbackAssetIfAllowed(localIdentifier: String) async -> DeviceAsset? {
        guard permissions.currentPermissions().canRead else {
            return nil
        }
        return await runOnWorkQueue { () -> DeviceAsset? in
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
            return fetched.firstObject.map(DeviceAsset.init(asset:))
        }
    }

    private func runOnWorkQueue<T: Sendable>(
        _ block: @escaping @Sendable () -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            workQueue.async {
                continuation.resume(returning: block())
            }
        }
    }
}

private final class SendableDeletionAsset: @unchecked Sendable {
    let asset: PHAsset

    init(_ asset: PHAsset) {
        self.asset = asset
    }
}
