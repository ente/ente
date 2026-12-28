import CoreLocation
import Foundation
import Photos
import UniformTypeIdentifiers

public enum DeviceMediaType: String, Sendable, Codable, Hashable {
    case image
    case video
    case livePhoto
    case other

    init(photoKitMediaType: PHAssetMediaType, subtypes: DeviceMediaSubtypes) {
        switch photoKitMediaType {
        case .image: self = subtypes.contains(.livePhoto) ? .livePhoto : .image
        case .video: self = .video
        default: self = .other
        }
    }
}

public enum PlaybackStyle: String, Sendable, Codable, Hashable {
    case image
    case imageAnimated
    case livePhoto
    case video
    case videoLooping
    case unsupported

    init(_ style: PHAsset.PlaybackStyle) {
        switch style {
        case .image: self = .image
        case .imageAnimated: self = .imageAnimated
        case .livePhoto: self = .livePhoto
        case .video: self = .video
        case .videoLooping: self = .videoLooping
        case .unsupported: self = .unsupported
        @unknown default: self = .unsupported
        }
    }
}

public enum MediaWorkload: String, Sendable, Codable, Hashable {
    case interactive
    case backgroundUpload
    case onDeviceAI

    var dispatchQoS: DispatchQoS {
        switch self {
        case .interactive: return .userInitiated
        case .backgroundUpload: return .utility
        case .onDeviceAI: return .background
        }
    }
}

public struct AccessScopeId: Sendable, Codable, Hashable {
    public static let loggedOut = AccessScopeId(rawValue: "logged-out")

    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

public struct DeviceMediaSubtypes: OptionSet, Sendable, Codable, Hashable {
    public let rawValue: UInt

    public init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    public static let panorama = Self(rawValue: 1 << 0)
    public static let hdr = Self(rawValue: 1 << 1)
    public static let screenshot = Self(rawValue: 1 << 2)
    public static let livePhoto = Self(rawValue: 1 << 3)
    public static let depthEffect = Self(rawValue: 1 << 4)
    public static let videoStreamed = Self(rawValue: 1 << 5)
    public static let videoHighFrameRate = Self(rawValue: 1 << 6)
    public static let videoTimelapse = Self(rawValue: 1 << 7)
    public static let videoCinematic = Self(rawValue: 1 << 8)
    public static let spatialMedia = Self(rawValue: 1 << 9)
    public static let videoScreenRecording = Self(rawValue: 1 << 10)

    init(photoKitSubtypes: PHAssetMediaSubtype) {
        var result: DeviceMediaSubtypes = []
        if photoKitSubtypes.contains(.photoPanorama) { result.insert(.panorama) }
        if photoKitSubtypes.contains(.photoHDR) { result.insert(.hdr) }
        if photoKitSubtypes.contains(.photoScreenshot) { result.insert(.screenshot) }
        if photoKitSubtypes.contains(.photoLive) { result.insert(.livePhoto) }
        if photoKitSubtypes.contains(.photoDepthEffect) { result.insert(.depthEffect) }
        if photoKitSubtypes.contains(.videoStreamed) { result.insert(.videoStreamed) }
        if photoKitSubtypes.contains(.videoHighFrameRate) { result.insert(.videoHighFrameRate) }
        if photoKitSubtypes.contains(.videoTimelapse) { result.insert(.videoTimelapse) }
        if photoKitSubtypes.contains(.videoCinematic) { result.insert(.videoCinematic) }
        if photoKitSubtypes.contains(.spatialMedia) { result.insert(.spatialMedia) }
        if photoKitSubtypes.contains(.videoScreenRecording) { result.insert(.videoScreenRecording) }
        self = result
    }
}

public enum DeviceAssetSourceType: String, Sendable, Codable, Hashable {
    case userLibrary
    case cloudShared
    case iTunesSynced
    case unknown

    init(photoKitSourceType: PHAssetSourceType) {
        if photoKitSourceType.contains(.typeCloudShared) {
            self = .cloudShared
        } else if photoKitSourceType.contains(.typeUserLibrary) {
            self = .userLibrary
        } else if photoKitSourceType.contains(.typeiTunesSynced) {
            self = .iTunesSynced
        } else {
            self = .unknown
        }
    }
}

public enum SharedLibraryStatus: String, Sendable, Codable, Hashable {
    case sharedAlbum
    case unknown
}

public struct DeviceLocation: Sendable, Codable, Hashable {
    public let latitude: Double
    public let longitude: Double
    public let altitude: Double?

    public init(latitude: Double, longitude: Double, altitude: Double? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
    }

    init?(clLocation: CLLocation?) {
        guard let location = clLocation else { return nil }
        let coordinate = location.coordinate
        guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        self.latitude = coordinate.latitude
        self.longitude = coordinate.longitude
        self.altitude = location.verticalAccuracy > 0 ? location.altitude : nil
    }
}

public struct DeviceAssetCapabilities: Sendable, Codable, Hashable {
    public let canDelete: Bool
    public let canEditContent: Bool
    public let canEditProperties: Bool

    public init(canDelete: Bool, canEditContent: Bool, canEditProperties: Bool) {
        self.canDelete = canDelete
        self.canEditContent = canEditContent
        self.canEditProperties = canEditProperties
    }
}

public struct DeviceAsset: Sendable, Codable, Hashable {
    public let localIdentifier: String
    public let mediaType: DeviceMediaType
    public let subtypes: DeviceMediaSubtypes
    public let sourceType: DeviceAssetSourceType
    public let sharedLibraryStatus: SharedLibraryStatus
    public let burstIdentifier: String?
    public let representsBurst: Bool
    public let creationDate: Date?
    public let modificationDate: Date?
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let durationSeconds: TimeInterval
    public let location: DeviceLocation?
    public let isFavorite: Bool
    public let isHidden: Bool
    public let hasAdjustments: Bool
    public let capabilities: DeviceAssetCapabilities
    public let adjustmentFormatIdentifier: String?
    public let playbackStyle: PlaybackStyle?
    public let addedDate: Date?

    public var revisionStamp: String {
        Self.makeRevisionStamp(
            modificationDate: modificationDate,
            hasAdjustments: hasAdjustments,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            mediaType: mediaType,
            subtypes: subtypes
        )
    }

    static func revisionStamp(for asset: PHAsset) -> String {
        let subtypes = DeviceMediaSubtypes(photoKitSubtypes: asset.mediaSubtypes)
        return makeRevisionStamp(
            modificationDate: asset.modificationDate,
            hasAdjustments: asset.hasAdjustments,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            mediaType: DeviceMediaType(photoKitMediaType: asset.mediaType, subtypes: subtypes),
            subtypes: subtypes
        )
    }

    private static func makeRevisionStamp(
        modificationDate: Date?,
        hasAdjustments: Bool,
        pixelWidth: Int,
        pixelHeight: Int,
        mediaType: DeviceMediaType,
        subtypes: DeviceMediaSubtypes
    ) -> String {
        let modMillis = modificationDate.map {
            Int64(($0.timeIntervalSince1970 * 1000.0).rounded())
        }
        let modPart = modMillis.map(String.init) ?? "none"
        return "\(modPart):\(hasAdjustments ? 1 : 0):\(pixelWidth)x\(pixelHeight):"
            + "\(mediaType.rawValue):\(subtypes.rawValue)"
    }

    public init(
        localIdentifier: String,
        mediaType: DeviceMediaType,
        subtypes: DeviceMediaSubtypes,
        sourceType: DeviceAssetSourceType,
        sharedLibraryStatus: SharedLibraryStatus,
        burstIdentifier: String?,
        representsBurst: Bool,
        creationDate: Date?,
        modificationDate: Date?,
        pixelWidth: Int,
        pixelHeight: Int,
        durationSeconds: TimeInterval,
        location: DeviceLocation?,
        isFavorite: Bool,
        isHidden: Bool,
        hasAdjustments: Bool,
        capabilities: DeviceAssetCapabilities,
        adjustmentFormatIdentifier: String? = nil,
        playbackStyle: PlaybackStyle? = nil,
        addedDate: Date? = nil
    ) {
        self.localIdentifier = localIdentifier
        self.mediaType = mediaType
        self.subtypes = subtypes
        self.sourceType = sourceType
        self.sharedLibraryStatus = sharedLibraryStatus
        self.burstIdentifier = burstIdentifier
        self.representsBurst = representsBurst
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.durationSeconds = durationSeconds
        self.location = location
        self.isFavorite = isFavorite
        self.isHidden = isHidden
        self.hasAdjustments = hasAdjustments
        self.capabilities = capabilities
        self.adjustmentFormatIdentifier = adjustmentFormatIdentifier
        self.playbackStyle = playbackStyle
        self.addedDate = addedDate
    }

    init(asset: PHAsset) {
        let subtypes = DeviceMediaSubtypes(photoKitSubtypes: asset.mediaSubtypes)
        let sourceType = DeviceAssetSourceType(photoKitSourceType: asset.sourceType)
        let sharedStatus: SharedLibraryStatus = sourceType == .cloudShared ? .sharedAlbum : .unknown
        self.init(
            localIdentifier: asset.localIdentifier,
            mediaType: DeviceMediaType(photoKitMediaType: asset.mediaType, subtypes: subtypes),
            subtypes: subtypes,
            sourceType: sourceType,
            sharedLibraryStatus: sharedStatus,
            burstIdentifier: asset.burstIdentifier,
            representsBurst: asset.representsBurst,
            creationDate: asset.creationDate,
            modificationDate: asset.modificationDate,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            durationSeconds: asset.duration,
            location: DeviceLocation(clLocation: asset.location),
            isFavorite: asset.isFavorite,
            isHidden: asset.isHidden,
            hasAdjustments: asset.hasAdjustments,
            capabilities: DeviceAssetCapabilities(
                canDelete: asset.canPerform(.delete),
                canEditContent: asset.canPerform(.content),
                canEditProperties: asset.canPerform(.properties)
            ),
            // Reading the adjustment format here makes library scans expensive.
            adjustmentFormatIdentifier: nil,
            playbackStyle: PlaybackStyle(asset.playbackStyle),
            addedDate: Self.readAddedDate(asset)
        )
    }

    private static func readAddedDate(_ asset: PHAsset) -> Date? {
        #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                return asset.addedDate
            }
        #endif
        return nil
    }
}

public enum DeviceAlbumKind: String, Sendable, Codable, Hashable {
    case recents
    case userAlbum
    case cloudSharedAlbum
    case favorites
    case videos
    case screenshots
    case panoramas
    case selfies
    case livePhotos
    case bursts
    case sloMo
    case timelapses
    case hidden
    case otherSmartAlbum

    public var isDerivableSmartAlbum: Bool {
        switch self {
        case .recents, .favorites, .videos, .screenshots, .panoramas, .selfies, .livePhotos,
            .bursts,
            .sloMo, .timelapses, .otherSmartAlbum:
            return true
        case .userAlbum, .cloudSharedAlbum, .hidden:
            return false
        }
    }
}

public struct DeviceAlbum: Sendable, Codable, Hashable {
    public let localIdentifier: String
    public let title: String
    public let kind: DeviceAlbumKind
    public let assetCount: Int
    public let coverAssetIdentifier: String?
    public let isCloudShared: Bool
    public let startDate: Date?
    public let endDate: Date?

    public init(
        localIdentifier: String,
        title: String,
        kind: DeviceAlbumKind,
        assetCount: Int,
        coverAssetIdentifier: String?,
        isCloudShared: Bool,
        startDate: Date?,
        endDate: Date?
    ) {
        self.localIdentifier = localIdentifier
        self.title = title
        self.kind = kind
        self.assetCount = assetCount
        self.coverAssetIdentifier = coverAssetIdentifier
        self.isCloudShared = isCloudShared
        self.startDate = startDate
        self.endDate = endDate
    }

    static func classifyKind(_ collection: PHAssetCollection) -> DeviceAlbumKind {
        switch collection.assetCollectionSubtype {
        case .smartAlbumUserLibrary:
            return .recents
        case .albumCloudShared:
            return .cloudSharedAlbum
        case .smartAlbumFavorites:
            return .favorites
        case .smartAlbumVideos:
            return .videos
        case .smartAlbumScreenshots:
            return .screenshots
        case .smartAlbumPanoramas:
            return .panoramas
        case .smartAlbumSelfPortraits:
            return .selfies
        case .smartAlbumLivePhotos:
            return .livePhotos
        case .smartAlbumBursts:
            return .bursts
        case .smartAlbumSlomoVideos:
            return .sloMo
        case .smartAlbumTimelapses:
            return .timelapses
        case .smartAlbumAllHidden:
            return .hidden
        default:
            return collection.assetCollectionType == .album ? .userAlbum : .otherSmartAlbum
        }
    }
}

public enum AssetResourceKind: String, Sendable, Codable, Hashable {
    case photo
    case video
    case audio
    case alternatePhoto
    case fullSizePhoto
    case fullSizeVideo
    case adjustmentData
    case adjustmentBasePhoto
    case pairedVideo
    case fullSizePairedVideo
    case adjustmentBasePairedVideo
    case adjustmentBaseVideo
    case photoProxy
    case other

    init(photoKitType: PHAssetResourceType) {
        switch photoKitType {
        case .photo: self = .photo
        case .video: self = .video
        case .audio: self = .audio
        case .alternatePhoto: self = .alternatePhoto
        case .fullSizePhoto: self = .fullSizePhoto
        case .fullSizeVideo: self = .fullSizeVideo
        case .adjustmentData: self = .adjustmentData
        case .adjustmentBasePhoto: self = .adjustmentBasePhoto
        case .pairedVideo: self = .pairedVideo
        case .fullSizePairedVideo: self = .fullSizePairedVideo
        case .adjustmentBasePairedVideo: self = .adjustmentBasePairedVideo
        case .adjustmentBaseVideo: self = .adjustmentBaseVideo
        case .photoProxy: self = .photoProxy
        @unknown default: self = .other
        }
    }
}

public struct AssetDetails: Sendable, Hashable {
    public enum Caption: Sendable, Hashable {
        case unavailable
        case available(String?)
    }

    public let originalFilename: String?
    public let caption: Caption
    public let adjustmentFormatIdentifier: String?

    init(asset: PHAsset) {
        self.adjustmentFormatIdentifier =
            asset.hasAdjustments ? asset.adjustmentFormatIdentifier : nil
        #if compiler(>=6.4)
            if #available(iOS 27.0, *) {
                let metadata = asset.extendedMetadata
                self.caption = .available(metadata.caption)
                if let name = metadata.originalFilename, !name.isEmpty {
                    self.originalFilename = name
                    return
                }
            } else {
                self.caption = .unavailable
            }
        #else
            self.caption = .unavailable
        #endif
        self.originalFilename = Self.originalFilename(
            in: PHAssetResource.assetResources(for: asset))
    }

    static func originalFilename(in resources: [PHAssetResource]) -> String? {
        for kind in [PHAssetResourceType.photo, .video, .alternatePhoto] {
            if let resource = resources.first(where: {
                $0.type == kind && !$0.originalFilename.isEmpty
            }) {
                return resource.originalFilename
            }
        }
        return nil
    }
}

public struct AssetResourceDescriptor: Sendable, Codable, Hashable {
    public let kind: AssetResourceKind
    public let originalFilename: String
    public let uniformTypeIdentifier: String
    public let isRawImage: Bool
    public let pixelWidth: Int?
    public let pixelHeight: Int?
    public let sizeBytes: Int64?

    public init(
        kind: AssetResourceKind,
        originalFilename: String,
        uniformTypeIdentifier: String,
        isRawImage: Bool? = nil,
        sizeBytes: Int64? = nil,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil
    ) {
        self.kind = kind
        self.originalFilename = originalFilename
        self.uniformTypeIdentifier = uniformTypeIdentifier
        self.isRawImage = isRawImage ?? Self.detectRawImage(uti: uniformTypeIdentifier)
        self.sizeBytes = sizeBytes
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    init(resource: PHAssetResource) {
        let uti = resource.uniformTypeIdentifier
        self.init(
            kind: AssetResourceKind(photoKitType: resource.type),
            originalFilename: resource.originalFilename,
            uniformTypeIdentifier: uti,
            isRawImage: Self.detectRawImage(uti: uti),
            sizeBytes: Self.readResourceSizeBytes(resource),
            pixelWidth: resource.pixelWidth > 0 ? resource.pixelWidth : nil,
            pixelHeight: resource.pixelHeight > 0 ? resource.pixelHeight : nil
        )
    }

    private static func readResourceSizeBytes(_ resource: PHAssetResource) -> Int64? {
        #if compiler(>=6.4)
            if #available(iOS 27.0, *) {
                return resource.dataSize.flatMap { $0 >= 0 ? Int64($0) : nil }
            }
        #endif
        return nil
    }

    static func detectRawImage(uti: String) -> Bool {
        guard !uti.isEmpty, let type = UTType(uti) else { return false }
        return type.conforms(to: .rawImage)
    }
}

public struct AssetResourceSummary: Sendable, Codable, Hashable {
    public let localIdentifier: String
    public let hasAdjustments: Bool
    public let resources: [AssetResourceDescriptor]
    public let primaryFilename: String?
    public let hasFullSizeEditedResource: Bool
    public let hasPairedVideo: Bool
    public let hasFullSizePairedVideo: Bool
    public let hasCompleteCurrentLivePair: Bool
    public let hasCompleteOriginalLivePair: Bool
    public let hasRawCompanion: Bool
    public let isLivePhotoComplete: Bool

    public init(
        localIdentifier: String,
        hasAdjustments: Bool,
        resources: [AssetResourceDescriptor],
        primaryFilename: String?,
        hasFullSizeEditedResource: Bool,
        hasPairedVideo: Bool,
        hasFullSizePairedVideo: Bool,
        hasCompleteCurrentLivePair: Bool,
        hasCompleteOriginalLivePair: Bool,
        hasRawCompanion: Bool,
        isLivePhotoComplete: Bool
    ) {
        self.localIdentifier = localIdentifier
        self.hasAdjustments = hasAdjustments
        self.resources = resources
        self.primaryFilename = primaryFilename
        self.hasFullSizeEditedResource = hasFullSizeEditedResource
        self.hasPairedVideo = hasPairedVideo
        self.hasFullSizePairedVideo = hasFullSizePairedVideo
        self.hasCompleteCurrentLivePair = hasCompleteCurrentLivePair
        self.hasCompleteOriginalLivePair = hasCompleteOriginalLivePair
        self.hasRawCompanion = hasRawCompanion
        self.isLivePhotoComplete = isLivePhotoComplete
    }

    init(asset: PHAsset, resources: [PHAssetResource]) {
        let descriptors = resources.map(AssetResourceDescriptor.init(resource:))
        let kinds = Set(descriptors.map(\.kind))
        let hasOriginalStill = kinds.contains(.photo) || kinds.contains(.alternatePhoto)
        let hasCompleteOriginalPair = hasOriginalStill && kinds.contains(.pairedVideo)
        let hasCompleteCurrentPair =
            kinds.contains(.fullSizePhoto) && kinds.contains(.fullSizePairedVideo)
        let isLive = asset.mediaType == .image && asset.mediaSubtypes.contains(.photoLive)
        let primaryFilename =
            AssetDetails.originalFilename(in: resources)
            ?? descriptors.first {
                ($0.kind == .fullSizePhoto || $0.kind == .fullSizeVideo)
                    && !$0.originalFilename.isEmpty
            }?.originalFilename

        self.init(
            localIdentifier: asset.localIdentifier,
            hasAdjustments: asset.hasAdjustments || kinds.contains(.adjustmentData),
            resources: descriptors,
            primaryFilename: primaryFilename,
            hasFullSizeEditedResource: kinds.contains(.fullSizePhoto)
                || kinds.contains(.fullSizeVideo)
                || kinds.contains(.fullSizePairedVideo),
            hasPairedVideo: kinds.contains(.pairedVideo) || kinds.contains(.fullSizePairedVideo),
            hasFullSizePairedVideo: kinds.contains(.fullSizePairedVideo),
            hasCompleteCurrentLivePair: hasCompleteCurrentPair,
            hasCompleteOriginalLivePair: hasCompleteOriginalPair,
            hasRawCompanion: descriptors.contains(where: \.isRawImage),
            isLivePhotoComplete: !isLive || hasCompleteCurrentPair || hasCompleteOriginalPair
        )
    }
}

public struct ExportDiagnosticEvent: Sendable, Hashable {
    public let operationId: UUID
    public let workload: MediaWorkload
    public let stage: String
    public let resourceKind: AssetResourceKind?
    public let attempt: Int
    public let outcome: String
    public let errorDomain: String?
    public let errorCode: Int?
    public let elapsedMillis: Int64

    public init(
        operationId: UUID,
        workload: MediaWorkload,
        stage: String,
        resourceKind: AssetResourceKind?,
        attempt: Int,
        outcome: String,
        errorDomain: String? = nil,
        errorCode: Int? = nil,
        elapsedMillis: Int64 = 0
    ) {
        self.operationId = operationId
        self.workload = workload
        self.stage = stage
        self.resourceKind = resourceKind
        self.attempt = attempt
        self.outcome = outcome
        self.errorDomain = errorDomain
        self.errorCode = errorCode
        self.elapsedMillis = elapsedMillis
    }
}

public enum DeviceMediaError: Error, Sendable, Hashable {
    case permissionDenied(readAccess: MediaReadAccess)
    case addPermissionDenied(writeAccess: MediaWriteAccess)
    case notVisible(localIdentifier: String)
    case assetModifiedDuringRead(localIdentifier: String)
    case resourceMissing(localIdentifier: String, rendition: String)
    case renditionUnavailable(rendition: String)
    case incompleteLivePhotoPair(localIdentifier: String)
    case unpairedLivePhotoResources(reason: String)
    case emptyResource
    case lengthMismatch(expected: Int64, actual: Int64)
    case networkRequired
    case cloudNetworkUnavailable(osCode: Int)
    case invalidResource(osCode: Int)
    case unsupportedRequest(osCode: Int)
    case libraryVolumeOffline
    case storageFull
    case scopeRetired
    case backgroundExpired
    case cancelled
    case backupExclusionFailed(path: String)
    case invalidCheckpoint
    case invalidInput(reason: String)
    case mutationNotSupported(reason: String)
    case osError(domain: String, code: Int, message: String)

    public var errorDomainForDiagnostics: String {
        switch self {
        case .osError(let domain, _, _): return domain
        case .cloudNetworkUnavailable, .invalidResource, .unsupportedRequest:
            return PHPhotosErrorDomain
        default:
            return "EnteDeviceMedia"
        }
    }

    public var errorCodeForDiagnostics: Int? {
        switch self {
        case .osError(_, let code, _): return code
        case .cloudNetworkUnavailable(let code), .invalidResource(let code),
            .unsupportedRequest(let code):
            return code
        default:
            return nil
        }
    }

    static func map(_ error: Error) -> DeviceMediaError {
        if let mediaError = error as? DeviceMediaError {
            return mediaError
        }
        let nsError = error as NSError
        if nsError.domain == PHPhotosErrorDomain {
            switch nsError.code {
            case PHPhotosError.userCancelled.rawValue:
                return .cancelled
            case PHPhotosError.networkAccessRequired.rawValue:
                return .networkRequired
            case PHPhotosError.networkError.rawValue:
                return .cloudNetworkUnavailable(osCode: nsError.code)
            case PHPhotosError.invalidResource.rawValue:
                return .invalidResource(osCode: nsError.code)
            case PHPhotosError.missingResource.rawValue:
                return .resourceMissing(localIdentifier: "", rendition: "missing")
            case PHPhotosError.notEnoughSpace.rawValue:
                return .storageFull
            case PHPhotosError.requestNotSupportedForAsset.rawValue,
                PHPhotosError.changeNotSupported.rawValue:
                return .unsupportedRequest(osCode: nsError.code)
            case PHPhotosError.libraryVolumeOffline.rawValue:
                return .libraryVolumeOffline
            case PHPhotosError.accessUserDenied.rawValue:
                return .permissionDenied(readAccess: .denied)
            case PHPhotosError.accessRestricted.rawValue:
                return .permissionDenied(readAccess: .restricted)
            default:
                return .osError(
                    domain: nsError.domain,
                    code: nsError.code,
                    message: nsError.localizedDescription
                )
            }
        }
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError {
            return .storageFull
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOSPC) {
            return .storageFull
        }
        if error is CancellationError {
            return .cancelled
        }
        return .osError(
            domain: nsError.domain,
            code: nsError.code,
            message: nsError.localizedDescription
        )
    }
}
