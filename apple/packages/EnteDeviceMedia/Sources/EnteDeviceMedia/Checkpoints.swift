import Foundation
import Photos

public struct LibraryScanOptions: Sendable, Codable, Hashable {
    public let batchSize: Int
    public let albumMemberChunkSize: Int
    public let includeAllBurstAssets: Bool
    public let includeHiddenAssets: Bool
    public let includeAlbums: Bool
    public let includeCloudSharedAlbums: Bool
    public let includeDerivableSmartAlbums: Bool

    public init(
        batchSize: Int = 500,
        albumMemberChunkSize: Int = 2_000,
        includeAllBurstAssets: Bool = true,
        includeHiddenAssets: Bool = false,
        includeAlbums: Bool = true,
        includeCloudSharedAlbums: Bool = false,
        includeDerivableSmartAlbums: Bool = false
    ) {
        self.batchSize = max(1, batchSize)
        self.albumMemberChunkSize = max(1, albumMemberChunkSize)
        self.includeAllBurstAssets = includeAllBurstAssets
        self.includeHiddenAssets = includeHiddenAssets
        self.includeAlbums = includeAlbums
        self.includeCloudSharedAlbums = includeCloudSharedAlbums
        self.includeDerivableSmartAlbums = includeDerivableSmartAlbums
    }
}

public struct LibraryScanCheckpoint: Sendable, Codable, Hashable {
    public static let currentSchemaVersion = 2

    public let schemaVersion: Int
    public let tokenData: Data
    public let readAccess: MediaReadAccess
    public let includeAllBurstAssets: Bool
    public let includeHiddenAssets: Bool
    public let includeAlbums: Bool
    public let includeCloudSharedAlbums: Bool
    public let includeDerivableSmartAlbums: Bool

    public init(
        tokenData: Data,
        readAccess: MediaReadAccess,
        includeAllBurstAssets: Bool,
        includeHiddenAssets: Bool,
        includeAlbums: Bool,
        includeCloudSharedAlbums: Bool,
        includeDerivableSmartAlbums: Bool,
        schemaVersion: Int = Self.currentSchemaVersion
    ) {
        self.schemaVersion = schemaVersion
        self.tokenData = tokenData
        self.readAccess = readAccess
        self.includeAllBurstAssets = includeAllBurstAssets
        self.includeHiddenAssets = includeHiddenAssets
        self.includeAlbums = includeAlbums
        self.includeCloudSharedAlbums = includeCloudSharedAlbums
        self.includeDerivableSmartAlbums = includeDerivableSmartAlbums
    }

    public func matchesOptions(_ options: LibraryScanOptions) -> Bool {
        includeAllBurstAssets == options.includeAllBurstAssets
            && includeHiddenAssets == options.includeHiddenAssets
            && includeAlbums == options.includeAlbums
            && includeCloudSharedAlbums == options.includeCloudSharedAlbums
            && includeDerivableSmartAlbums == options.includeDerivableSmartAlbums
    }

    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    public static func decode(from data: Data) throws -> LibraryScanCheckpoint {
        guard let checkpoint = try? JSONDecoder().decode(LibraryScanCheckpoint.self, from: data),
            checkpoint.schemaVersion == currentSchemaVersion
        else {
            throw DeviceMediaError.invalidCheckpoint
        }
        return checkpoint
    }

    static func archiveToken(_ token: PHPersistentChangeToken) throws -> Data {
        try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }

    func unarchiveToken() throws -> PHPersistentChangeToken {
        guard
            let token = try NSKeyedUnarchiver.unarchivedObject(
                ofClass: PHPersistentChangeToken.self,
                from: tokenData
            )
        else {
            throw DeviceMediaError.invalidCheckpoint
        }
        return token
    }
}

public enum ScanUnseenPolicy: String, Sendable, Codable, Hashable {
    /// iOS 16+ hidden assets can disappear from fetches even under full access.
    case markDeletedOrHidden
    case markAccessLost
}

public enum FullScanBatch: Sendable, Hashable {
    case assets(scanId: UUID, items: [DeviceAsset])
    case albumBegin(scanId: UUID, album: DeviceAlbum)
    case albumMembersChunk(scanId: UUID, albumIdentifier: String, assetIdentifiers: [String])
    case albumEnd(scanId: UUID, albumIdentifier: String)
}

public enum RescanReason: String, Sendable, Codable, Hashable {
    case tokenExpired
    case changeDetailsUnavailable
    case scopeChanged
    case limitedAccessRequiresFullReconciliation
    case optionsChanged
    case permissionChangedMidScan
    case visibilityChangedMidScan
    case invalidCheckpoint
}

public enum FullScanOutcome: Sendable, Hashable {
    case completed(
        scanId: UUID,
        checkpoint: LibraryScanCheckpoint,
        unseenPolicy: ScanUnseenPolicy,
        scannedAssetCount: Int,
        scannedAlbumCount: Int
    )
    case accessLost(scanId: UUID, readAccess: MediaReadAccess)
    case invalidated(scanId: UUID, reason: RescanReason)
}

public enum IncrementalAlbumEvent: Sendable, Hashable {
    case albumBegin(DeviceAlbum)
    case albumMembersChunk(albumIdentifier: String, assetIdentifiers: [String])
    case albumEnd(albumIdentifier: String)
}

public struct IncrementalChangeBatch: Sendable, Hashable {
    public let upsertedAssets: [DeviceAsset]
    public let deletedAssetIdentifiers: [String]
    public let unavailableAssetIdentifiers: [String]
    public let albumEvents: [IncrementalAlbumEvent]
    public let deletedAlbumIdentifiers: [String]
    /// Set only on the final chunk of a boundary so partial chunks never advance the cursor.
    public let checkpoint: LibraryScanCheckpoint?

    public init(
        upsertedAssets: [DeviceAsset],
        deletedAssetIdentifiers: [String],
        unavailableAssetIdentifiers: [String],
        albumEvents: [IncrementalAlbumEvent],
        deletedAlbumIdentifiers: [String],
        checkpoint: LibraryScanCheckpoint?
    ) {
        self.upsertedAssets = upsertedAssets
        self.deletedAssetIdentifiers = deletedAssetIdentifiers
        self.unavailableAssetIdentifiers = unavailableAssetIdentifiers
        self.albumEvents = albumEvents
        self.deletedAlbumIdentifiers = deletedAlbumIdentifiers
        self.checkpoint = checkpoint
    }
}

public enum IncrementalScanOutcome: Sendable, Hashable {
    case upToDate(checkpoint: LibraryScanCheckpoint)
    case applied(checkpoint: LibraryScanCheckpoint, batchCount: Int)
    case requiresFullRescan(reason: RescanReason)
    case accessLost(readAccess: MediaReadAccess)
}

public enum AssetReconciliationState: Sendable, Hashable {
    case present(DeviceAsset)
    case accessLostOrUnselected
    case missingOrHidden
}

public struct AssetReconciliationResult: Sendable, Hashable {
    public let readAccess: MediaReadAccess
    public let visibilityRevision: UInt64
    public let entries: [String: AssetReconciliationState]

    public init(
        readAccess: MediaReadAccess,
        visibilityRevision: UInt64,
        entries: [String: AssetReconciliationState]
    ) {
        self.readAccess = readAccess
        self.visibilityRevision = visibilityRevision
        self.entries = entries
    }
}
