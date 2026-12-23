import Foundation
import Photos

public final class DeviceMediaLibrary: @unchecked Sendable {
    public static let shared = DeviceMediaLibrary()

    public let permissions: MediaPermissionManager
    public let scanner: LibraryScanner
    public let observer: LibraryChangeObserver
    public let cloudIdentifiers: CloudIdentifierResolver
    public let staging: StagingArea
    public let acquisition: ResourceAcquisition
    public let thumbnails: ThumbnailAndViewerLoader
    public let mutations: MediaMutations

    public init(
        photoLibrary: PHPhotoLibrary = .shared(),
        stagingConfiguration: StagingConfiguration = StagingConfiguration(),
        maxConcurrentThumbnailDecodes: Int = 4,
        maxConcurrentAIThumbnailDecodes: Int = 1,
        thumbnailMemoryCacheLimitBytes: Int = 64 * 1024 * 1024
    ) {
        let permissionManager = MediaPermissionManager()
        let stagingArea = StagingArea.sharedOwner(configuration: stagingConfiguration)
        let changeObserver = LibraryChangeObserver(
            photoLibrary: photoLibrary,
            permissions: permissionManager
        )
        let thumbnailLoader = ThumbnailAndViewerLoader(
            maxConcurrentDecodes: maxConcurrentThumbnailDecodes,
            maxConcurrentAIDecodes: maxConcurrentAIThumbnailDecodes,
            memoryCacheLimitBytes: thumbnailMemoryCacheLimitBytes,
            permissions: permissionManager
        )

        self.permissions = permissionManager
        self.scanner = LibraryScanner(photoLibrary: photoLibrary, permissions: permissionManager)
        self.observer = changeObserver
        self.cloudIdentifiers = CloudIdentifierResolver(
            photoLibrary: photoLibrary,
            permissions: permissionManager
        )
        self.staging = stagingArea
        self.acquisition = ResourceAcquisition(
            stagingArea: stagingArea,
            permissions: permissionManager
        )
        self.thumbnails = thumbnailLoader
        self.mutations = MediaMutations(photoLibrary: photoLibrary, permissions: permissionManager)
    }

    @discardableResult
    public func refreshOnForegroundResume() -> AccessStateSnapshot {
        permissions.refreshOnForegroundResume()
    }

    public func retireScope(_ scope: AccessScopeId) async {
        await acquisition.retireScope(scope)
    }

    public func cancelBackgroundWork() async {
        await acquisition.cancelBackgroundWork()
    }

    public func clearCaches() {
        thumbnails.invalidateForVisibilityChange()
    }
}
