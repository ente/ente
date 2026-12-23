import AVFoundation
import CoreLocation
import Foundation
import ImageIO
import Photos

public struct SaveAssetRequest: Sendable {
    public let fileURL: URL
    public let expectedByteCount: Int64?
    public let originalFilename: String?
    public let creationDate: Date?
    public let location: DeviceLocation?
    public let albumIdentifier: String?

    public init(
        fileURL: URL,
        expectedByteCount: Int64? = nil,
        originalFilename: String? = nil,
        creationDate: Date? = nil,
        location: DeviceLocation? = nil,
        albumIdentifier: String? = nil
    ) {
        self.fileURL = fileURL
        self.expectedByteCount = expectedByteCount
        self.originalFilename = originalFilename
        self.creationDate = creationDate
        self.location = location
        self.albumIdentifier = albumIdentifier
    }
}

public struct SaveLivePhotoRequest: Sendable {
    public let imageFileURL: URL
    public let videoFileURL: URL
    public let expectedImageByteCount: Int64?
    public let expectedVideoByteCount: Int64?
    public let originalFilename: String?
    public let creationDate: Date?
    public let location: DeviceLocation?
    public let albumIdentifier: String?

    public init(
        imageFileURL: URL,
        videoFileURL: URL,
        expectedImageByteCount: Int64? = nil,
        expectedVideoByteCount: Int64? = nil,
        originalFilename: String? = nil,
        creationDate: Date? = nil,
        location: DeviceLocation? = nil,
        albumIdentifier: String? = nil
    ) {
        self.imageFileURL = imageFileURL
        self.videoFileURL = videoFileURL
        self.expectedImageByteCount = expectedImageByteCount
        self.expectedVideoByteCount = expectedVideoByteCount
        self.originalFilename = originalFilename
        self.creationDate = creationDate
        self.location = location
        self.albumIdentifier = albumIdentifier
    }
}

public enum AlbumPlacementOutcome: Sendable, Hashable {
    case notRequested
    case added(albumIdentifier: String)
    case albumNotFound
    case albumNotEditable
    case skippedUnderAddOnly
}

public struct SavedAssetResult: Sendable, Hashable {
    public let localIdentifier: String
    public let asset: DeviceAsset?
    public let albumPlacement: AlbumPlacementOutcome

    public init(
        localIdentifier: String,
        asset: DeviceAsset?,
        albumPlacement: AlbumPlacementOutcome
    ) {
        self.localIdentifier = localIdentifier
        self.asset = asset
        self.albumPlacement = albumPlacement
    }
}

public final class MediaSaver: @unchecked Sendable {
    private let photoLibrary: PHPhotoLibrary
    private let workQueue = DispatchQueue(
        label: "io.ente.devicemedia.saver",
        qos: .userInitiated
    )

    public init(photoLibrary: PHPhotoLibrary = .shared()) {
        self.photoLibrary = photoLibrary
    }

    public func currentAddAccess() -> MediaWriteAccess {
        MediaWriteAccess(status: PHPhotoLibrary.authorizationStatus(for: .addOnly))
    }

    public func requestAddAccess() async -> MediaWriteAccess {
        let status = await PHPhotoLibrary.requestAccess(for: .addOnly)
        return MediaWriteAccess(status: status)
    }

    public func savePhoto(_ request: SaveAssetRequest) async throws -> SavedAssetResult {
        try await saveSingleResource(
            request: request,
            resourceType: .photo,
            resolveAlbum: { id in (nil, id == nil ? .notRequested : .skippedUnderAddOnly) },
            readbackAsset: { _ in nil }
        )
    }

    public func saveVideo(_ request: SaveAssetRequest) async throws -> SavedAssetResult {
        try await saveSingleResource(
            request: request,
            resourceType: .video,
            resolveAlbum: { id in (nil, id == nil ? .notRequested : .skippedUnderAddOnly) },
            readbackAsset: { _ in nil }
        )
    }

    // The files must already have matching Live Photo content identifiers.
    public func saveLivePhoto(_ request: SaveLivePhotoRequest) async throws -> SavedAssetResult {
        try await saveLivePhoto(
            request: request,
            resolveAlbum: { id in (nil, id == nil ? .notRequested : .skippedUnderAddOnly) },
            readbackAsset: { _ in nil }
        )
    }

    internal func saveSingleResource(
        request: SaveAssetRequest,
        resourceType: PHAssetResourceType,
        canAddOverride: (() -> Bool)? = nil,
        resolveAlbum: (String?) async -> (SendableAlbumCollection?, AlbumPlacementOutcome),
        readbackAsset: (String) async -> DeviceAsset?
    ) async throws -> SavedAssetResult {
        try ensureCanAdd(override: canAddOverride)
        try await validateSourceFile(
            url: request.fileURL,
            expectedByteCount: request.expectedByteCount
        )

        let result = LockedValue<(String, AlbumPlacementOutcome)?>(nil)
        let (targetAlbum, placement) = await resolveAlbum(request.albumIdentifier)

        do {
            try await photoLibrary.commitChanges {
                let creation = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                if let filename = request.originalFilename, !filename.isEmpty {
                    options.originalFilename = filename
                }
                creation.addResource(with: resourceType, fileURL: request.fileURL, options: options)
                Self.applyMetadata(
                    to: creation,
                    creationDate: request.creationDate,
                    location: request.location
                )
                if let placeholder = creation.placeholderForCreatedAsset {
                    result.set(
                        (
                            placeholder.localIdentifier,
                            Self.place(placeholder, in: targetAlbum, placement: placement)
                        ))
                }
            }
        } catch {
            throw DeviceMediaError.map(error)
        }

        guard let (localId, outcome) = result.get() else {
            throw DeviceMediaError.osError(
                domain: PHPhotosErrorDomain,
                code: PHPhotosError.internalError.rawValue,
                message: "PhotoKit created asset without returning a localIdentifier"
            )
        }
        let asset = await readbackAsset(localId)
        return SavedAssetResult(
            localIdentifier: localId,
            asset: asset,
            albumPlacement: outcome
        )
    }

    internal func saveLivePhoto(
        request: SaveLivePhotoRequest,
        canAddOverride: (() -> Bool)? = nil,
        resolveAlbum: (String?) async -> (SendableAlbumCollection?, AlbumPlacementOutcome),
        readbackAsset: (String) async -> DeviceAsset?
    ) async throws -> SavedAssetResult {
        try ensureCanAdd(override: canAddOverride)
        try await validateSourceFile(
            url: request.imageFileURL,
            expectedByteCount: request.expectedImageByteCount
        )
        try await validateSourceFile(
            url: request.videoFileURL,
            expectedByteCount: request.expectedVideoByteCount
        )

        let requiredTypes = [
            NSNumber(value: PHAssetResourceType.photo.rawValue),
            NSNumber(value: PHAssetResourceType.pairedVideo.rawValue),
        ]
        guard PHAssetCreationRequest.supportsAssetResourceTypes(requiredTypes) else {
            throw DeviceMediaError.mutationNotSupported(
                reason: "PhotoKit rejected Live Photo creation resource types"
            )
        }

        try await LivePhotoPairingValidator.verifyMatchingContentIdentifier(
            imageURL: request.imageFileURL,
            videoURL: request.videoFileURL,
            queue: workQueue
        )

        let result = LockedValue<(String, AlbumPlacementOutcome)?>(nil)
        let (targetAlbum, placement) = await resolveAlbum(request.albumIdentifier)

        do {
            try await photoLibrary.commitChanges {
                let creation = PHAssetCreationRequest.forAsset()
                let photoOptions = PHAssetResourceCreationOptions()
                if let filename = request.originalFilename, !filename.isEmpty {
                    photoOptions.originalFilename = filename
                }
                creation.addResource(
                    with: .photo,
                    fileURL: request.imageFileURL,
                    options: photoOptions
                )

                let videoOptions = PHAssetResourceCreationOptions()
                if let filename = request.originalFilename, !filename.isEmpty {
                    let stem = URL(fileURLWithPath: filename).deletingPathExtension()
                        .lastPathComponent
                    let videoExt = request.videoFileURL.pathExtension
                    videoOptions.originalFilename =
                        videoExt.isEmpty ? "\(stem).mov" : "\(stem).\(videoExt)"
                }
                creation.addResource(
                    with: .pairedVideo,
                    fileURL: request.videoFileURL,
                    options: videoOptions
                )

                Self.applyMetadata(
                    to: creation,
                    creationDate: request.creationDate,
                    location: request.location
                )
                if let placeholder = creation.placeholderForCreatedAsset {
                    result.set(
                        (
                            placeholder.localIdentifier,
                            Self.place(placeholder, in: targetAlbum, placement: placement)
                        ))
                }
            }
        } catch {
            throw DeviceMediaError.map(error)
        }

        guard let (localId, outcome) = result.get() else {
            throw DeviceMediaError.osError(
                domain: PHPhotosErrorDomain,
                code: PHPhotosError.internalError.rawValue,
                message: "PhotoKit created Live Photo without returning a localIdentifier"
            )
        }
        let asset = await readbackAsset(localId)
        return SavedAssetResult(
            localIdentifier: localId,
            asset: asset,
            albumPlacement: outcome
        )
    }

    private static func place(
        _ placeholder: PHObjectPlaceholder,
        in album: SendableAlbumCollection?,
        placement: AlbumPlacementOutcome
    ) -> AlbumPlacementOutcome {
        guard let album else { return placement }
        guard let change = PHAssetCollectionChangeRequest(for: album.collection) else {
            return .albumNotEditable
        }
        change.addAssets([placeholder] as NSArray)
        return placement
    }

    private func ensureCanAdd(override: (() -> Bool)?) throws {
        if let override, override() {
            return
        }
        let addAccess = currentAddAccess()
        guard addAccess.canAdd else {
            throw DeviceMediaError.addPermissionDenied(writeAccess: addAccess)
        }
    }

    private func validateSourceFile(url: URL, expectedByteCount: Int64?) async throws {
        try await runCancellableOffMain(on: workQueue) { cancel in
            try cancel.throwIfCancelled()
            let fm = FileManager.default
            guard fm.fileExists(atPath: url.path) else {
                throw DeviceMediaError.invalidInput(reason: "Save source file does not exist")
            }
            let attrs = try fm.attributesOfItem(atPath: url.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 0 else {
                throw DeviceMediaError.emptyResource
            }
            if let expectedByteCount, size != expectedByteCount {
                throw DeviceMediaError.lengthMismatch(expected: expectedByteCount, actual: size)
            }
        }
    }

    private static func applyMetadata(
        to request: PHAssetCreationRequest,
        creationDate: Date?,
        location: DeviceLocation?
    ) {
        if let creationDate {
            request.creationDate = creationDate
        }
        guard let location else { return }
        let coordinate = CLLocationCoordinate2D(
            latitude: location.latitude, longitude: location.longitude)
        if let altitude = location.altitude, altitude.isFinite {
            request.location = CLLocation(
                coordinate: coordinate,
                altitude: altitude,
                horizontalAccuracy: 0,
                verticalAccuracy: 1,
                timestamp: creationDate ?? Date()
            )
        } else {
            request.location = CLLocation(
                latitude: coordinate.latitude, longitude: coordinate.longitude)
        }
    }
}

final class SendableAlbumCollection: @unchecked Sendable {
    let collection: PHAssetCollection

    init(_ collection: PHAssetCollection) {
        self.collection = collection
    }
}

final class LockedValue<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private enum LivePhotoPairingValidator {
    private static let appleMakerContentIdKey = "17"

    static func verifyMatchingContentIdentifier(
        imageURL: URL,
        videoURL: URL,
        queue: DispatchQueue
    ) async throws {
        let imageId = try await runCancellableOffMain(on: queue) { cancel in
            try cancel.throwIfCancelled()
            return readImageContentIdentifier(at: imageURL)
        }
        guard let imageId, !imageId.isEmpty else {
            throw DeviceMediaError.unpairedLivePhotoResources(
                reason: "Live Photo image is missing Apple MakerNote content identifier"
            )
        }

        try Task.checkCancellation()
        let videoId = try await readVideoContentIdentifier(at: videoURL)
        guard let videoId, !videoId.isEmpty else {
            throw DeviceMediaError.unpairedLivePhotoResources(
                reason: "Live Photo movie is missing QuickTime content identifier"
            )
        }

        guard imageId == videoId else {
            throw DeviceMediaError.unpairedLivePhotoResources(
                reason: "Live Photo image and movie content identifiers do not match"
            )
        }
    }

    private static func readImageContentIdentifier(at url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let makerApple = props[kCGImagePropertyMakerAppleDictionary] as? [String: Any],
            let value = makerApple[appleMakerContentIdKey] as? String,
            !value.isEmpty
        else {
            return nil
        }
        return value
    }

    private static func readVideoContentIdentifier(at url: URL) async throws -> String? {
        let asset = AVURLAsset(url: url)
        let metadata: [AVMetadataItem]
        do {
            metadata = try await asset.load(.metadata)
        } catch {
            if Task.isCancelled || error is CancellationError {
                throw DeviceMediaError.cancelled
            }
            return nil
        }
        let items = AVMetadataItem.metadataItems(
            from: metadata,
            filteredByIdentifier: .quickTimeMetadataContentIdentifier
        )
        for item in items {
            try Task.checkCancellation()
            if let value = try? await item.load(.stringValue), !value.isEmpty {
                return value
            }
        }
        return nil
    }
}
