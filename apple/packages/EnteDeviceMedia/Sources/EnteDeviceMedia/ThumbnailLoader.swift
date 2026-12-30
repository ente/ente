import AVFoundation
import CoreGraphics
import Foundation
import Photos
import UIKit

public enum ThumbnailContentMode: Sendable, Hashable {
    case aspectFill
    case aspectFit

    var photoKitMode: PHImageContentMode {
        switch self {
        case .aspectFill: return .aspectFill
        case .aspectFit: return .aspectFit
        }
    }
}

public struct ThumbnailResult: @unchecked Sendable {
    public let image: UIImage
    public let isDegraded: Bool

    public init(image: UIImage, isDegraded: Bool) {
        self.image = image
        self.isDegraded = isDegraded
    }
}

public struct ViewerImageData: Sendable {
    public let data: Data
    public let uniformTypeIdentifier: String?
    public let orientation: CGImagePropertyOrientation

    public init(data: Data, uniformTypeIdentifier: String?, orientation: CGImagePropertyOrientation)
    {
        self.data = data
        self.uniformTypeIdentifier = uniformTypeIdentifier
        self.orientation = orientation
    }
}

public struct ViewerVideoAsset: @unchecked Sendable {
    public let avAsset: AVAsset
    public let audioMix: AVAudioMix?

    public init(avAsset: AVAsset, audioMix: AVAudioMix?) {
        self.avAsset = avAsset
        self.audioMix = audioMix
    }
}

public struct ViewerLivePhoto: @unchecked Sendable {
    public let livePhoto: PHLivePhoto

    public init(livePhoto: PHLivePhoto) {
        self.livePhoto = livePhoto
    }
}

public final class ThumbnailAndViewerLoader: @unchecked Sendable {
    public static let maxPreheatBatchSize = 64

    private let imageManager = PHCachingImageManager()
    private let cache = NSCache<NSString, UIImage>()
    private let localGate: AsyncConcurrencyGate
    private let networkGate: AsyncConcurrencyGate
    private let aiGate: AsyncConcurrencyGate
    private let permissions: MediaPermissionManager
    private let preheatQueue = DispatchQueue(
        label: "io.ente.devicemedia.thumbnails.preheat",
        qos: .utility
    )
    private let fetchQueue = DispatchQueue(
        label: "io.ente.devicemedia.thumbnails.fetch",
        qos: .userInitiated
    )
    private var visibilityListenerId: UUID?

    public init(
        maxConcurrentDecodes: Int = 4,
        maxConcurrentNetworkDecodes: Int = 2,
        maxConcurrentAIDecodes: Int = 1,
        memoryCacheLimitBytes: Int = 64 * 1024 * 1024,
        permissions: MediaPermissionManager
    ) {
        self.localGate = AsyncConcurrencyGate(limit: max(1, maxConcurrentDecodes))
        self.networkGate = AsyncConcurrencyGate(limit: max(1, maxConcurrentNetworkDecodes))
        self.aiGate = AsyncConcurrencyGate(limit: max(1, maxConcurrentAIDecodes))
        self.permissions = permissions
        self.cache.totalCostLimit = max(1, memoryCacheLimitBytes)
        self.visibilityListenerId = permissions.addVisibilityChangeListener { [weak self] _ in
            self?.invalidateForVisibilityChange()
        }
    }

    deinit {
        if let id = visibilityListenerId {
            permissions.removeVisibilityChangeListener(id)
        }
        imageManager.stopCachingImagesForAllAssets()
    }

    public func clearMemoryCache() {
        cache.removeAllObjects()
    }

    public func invalidateForVisibilityChange() {
        cache.removeAllObjects()
        stopPreheatingAll()
    }

    public func startPreheating(
        localIdentifiers: [String],
        targetPixelSize: CGSize,
        contentMode: ThumbnailContentMode = .aspectFill,
        includeHiddenAssets: Bool = false,
        includeCloudSharedAssets: Bool = false
    ) {
        guard !localIdentifiers.isEmpty, Self.isValidTargetSize(targetPixelSize) else { return }
        let bounded = Array(localIdentifiers.prefix(Self.maxPreheatBatchSize))
        let startState = permissions.currentState()
        guard startState.permissions.canRead else { return }

        preheatQueue.async { [weak self] in
            guard let self else { return }
            let liveState = self.permissions.currentState()
            guard liveState.permissions.canRead,
                liveState.visibilityRevision == startState.visibilityRevision
            else {
                return
            }
            let assets = self.fetchPHAssetsSync(
                localIdentifiers: bounded,
                includeHiddenAssets: includeHiddenAssets,
                includeCloudSharedAssets: includeCloudSharedAssets
            )
            guard !assets.isEmpty else { return }
            let options = self.makeThumbnailOptions(networkAllowed: false)
            self.imageManager.startCachingImages(
                for: assets,
                targetSize: targetPixelSize,
                contentMode: contentMode.photoKitMode,
                options: options
            )
        }
    }

    public func stopPreheating(
        localIdentifiers: [String],
        targetPixelSize: CGSize,
        contentMode: ThumbnailContentMode = .aspectFill,
        includeHiddenAssets: Bool = false,
        includeCloudSharedAssets: Bool = false
    ) {
        guard !localIdentifiers.isEmpty, Self.isValidTargetSize(targetPixelSize) else { return }
        let bounded = Array(localIdentifiers.prefix(Self.maxPreheatBatchSize))
        preheatQueue.async { [weak self] in
            guard let self else { return }
            let assets = self.fetchPHAssetsSync(
                localIdentifiers: bounded,
                includeHiddenAssets: includeHiddenAssets,
                includeCloudSharedAssets: includeCloudSharedAssets
            )
            guard !assets.isEmpty else { return }
            let options = self.makeThumbnailOptions(networkAllowed: false)
            self.imageManager.stopCachingImages(
                for: assets,
                targetSize: targetPixelSize,
                contentMode: contentMode.photoKitMode,
                options: options
            )
        }
    }

    public func stopPreheatingAll() {
        preheatQueue.async { [weak self] in
            self?.imageManager.stopCachingImagesForAllAssets()
        }
    }

    public func cachedThumbnail(
        for asset: DeviceAsset,
        targetPixelSize: CGSize,
        contentMode: ThumbnailContentMode = .aspectFill,
        includeHiddenAssets: Bool = false,
        includeCloudSharedAssets: Bool = false
    ) -> UIImage? {
        cachedThumbnail(
            localIdentifier: asset.localIdentifier,
            revisionStamp: asset.revisionStamp,
            targetPixelSize: targetPixelSize,
            contentMode: contentMode,
            isHidden: asset.isHidden,
            isCloudShared: asset.sourceType == .cloudShared,
            includeHiddenAssets: includeHiddenAssets,
            includeCloudSharedAssets: includeCloudSharedAssets
        )
    }

    public func cachedThumbnail(
        localIdentifier: String,
        revisionStamp: String,
        targetPixelSize: CGSize,
        contentMode: ThumbnailContentMode = .aspectFill,
        isHidden: Bool = false,
        isCloudShared: Bool = false,
        includeHiddenAssets: Bool = false,
        includeCloudSharedAssets: Bool = false
    ) -> UIImage? {
        try? lookupThumbnail(
            localIdentifier: localIdentifier,
            revisionStamp: revisionStamp,
            targetPixelSize: targetPixelSize,
            contentMode: contentMode,
            isHidden: isHidden,
            isCloudShared: isCloudShared,
            includeHiddenAssets: includeHiddenAssets,
            includeCloudSharedAssets: includeCloudSharedAssets
        )
    }

    public func bestCachedThumbnail(
        localIdentifier: String,
        revisionStamp: String,
        candidatePixelSizes: [Int],
        contentMode: ThumbnailContentMode = .aspectFill
    ) -> (pixelSize: Int, image: UIImage)? {
        guard let revision = try? permissions.requireReadAccess() else { return nil }
        for pixels in candidatePixelSizes {
            let size = CGSize(width: pixels, height: pixels)
            guard Self.isValidTargetSize(size) else { continue }
            let key = cacheKey(
                localIdentifier: localIdentifier,
                revisionStamp: revisionStamp,
                visibilityRevision: revision,
                isHidden: false,
                isCloudShared: false,
                size: size,
                mode: contentMode
            )
            if let image = cache.object(forKey: key) {
                return (pixels, image)
            }
        }
        return nil
    }

    private func lookupThumbnail(
        localIdentifier: String,
        revisionStamp: String?,
        targetPixelSize: CGSize,
        contentMode: ThumbnailContentMode,
        isHidden: Bool,
        isCloudShared: Bool,
        includeHiddenAssets: Bool,
        includeCloudSharedAssets: Bool
    ) throws -> UIImage? {
        guard Self.isValidTargetSize(targetPixelSize) else {
            throw DeviceMediaError.invalidInput(reason: "Invalid target pixel size")
        }
        let visibilityRevision = try permissions.requireReadAccess()
        guard !isHidden || includeHiddenAssets, !isCloudShared || includeCloudSharedAssets else {
            throw DeviceMediaError.notVisible(localIdentifier: localIdentifier)
        }
        guard let revisionStamp else { return nil }
        let key = cacheKey(
            localIdentifier: localIdentifier,
            revisionStamp: revisionStamp,
            visibilityRevision: visibilityRevision,
            isHidden: isHidden,
            isCloudShared: isCloudShared,
            size: targetPixelSize,
            mode: contentMode
        )
        return cache.object(forKey: key)
    }

    public func loadThumbnail(
        for asset: DeviceAsset,
        targetPixelSize: CGSize,
        contentMode: ThumbnailContentMode = .aspectFill,
        networkPolicy: MediaNetworkPolicy = .localOnly,
        workload: MediaWorkload = .interactive,
        includeHiddenAssets: Bool = false,
        includeCloudSharedAssets: Bool = false
    ) async throws -> ThumbnailResult {
        try await loadThumbnail(
            localIdentifier: asset.localIdentifier,
            revisionStamp: asset.revisionStamp,
            targetPixelSize: targetPixelSize,
            contentMode: contentMode,
            networkPolicy: networkPolicy,
            workload: workload,
            isHidden: asset.isHidden,
            isCloudShared: asset.sourceType == .cloudShared,
            includeHiddenAssets: includeHiddenAssets,
            includeCloudSharedAssets: includeCloudSharedAssets
        )
    }

    public func loadThumbnail(
        localIdentifier: String,
        revisionStamp: String? = nil,
        targetPixelSize: CGSize,
        contentMode: ThumbnailContentMode = .aspectFill,
        networkPolicy: MediaNetworkPolicy = .localOnly,
        workload: MediaWorkload = .interactive,
        isHidden: Bool = false,
        isCloudShared: Bool = false,
        includeHiddenAssets: Bool = false,
        includeCloudSharedAssets: Bool = false
    ) async throws -> ThumbnailResult {
        try Task.checkCancellation()
        if let hit = try lookupThumbnail(
            localIdentifier: localIdentifier,
            revisionStamp: workload == .interactive ? revisionStamp : nil,
            targetPixelSize: targetPixelSize,
            contentMode: contentMode,
            isHidden: isHidden,
            isCloudShared: isCloudShared,
            includeHiddenAssets: includeHiddenAssets,
            includeCloudSharedAssets: includeCloudSharedAssets
        ) {
            return ThumbnailResult(image: hit, isDegraded: false)
        }

        let gate: AsyncConcurrencyGate
        if workload == .onDeviceAI {
            gate = aiGate
        } else {
            gate = networkPolicy.isNetworkAccessAllowed ? networkGate : localGate
        }

        try await gate.acquire()
        defer { gate.release() }

        let visibilityRevision = try permissions.requireReadAccess()
        try Task.checkCancellation()

        let resolved:
            (asset: SendablePHAsset, revisionStamp: String, isHidden: Bool, isCloudShared: Bool) =
                try await runCancellableOffMain(on: fetchQueue) { cancel in
                    try cancel.throwIfCancelled()
                    guard
                        let phAsset = self.fetchSinglePHAssetSync(
                            localIdentifier: localIdentifier,
                            includeHiddenAssets: includeHiddenAssets,
                            includeCloudSharedAssets: includeCloudSharedAssets
                        )
                    else {
                        throw DeviceMediaError.notVisible(localIdentifier: localIdentifier)
                    }
                    return (
                        SendablePHAsset(phAsset),
                        DeviceAsset.revisionStamp(for: phAsset),
                        phAsset.isHidden,
                        phAsset.sourceType.contains(.typeCloudShared)
                    )
                }

        let key = cacheKey(
            localIdentifier: localIdentifier,
            revisionStamp: resolved.revisionStamp,
            visibilityRevision: visibilityRevision,
            isHidden: resolved.isHidden,
            isCloudShared: resolved.isCloudShared,
            size: targetPixelSize,
            mode: contentMode
        )
        try Task.checkCancellation()
        try permissions.requireReadAccess(revision: visibilityRevision)
        if let hit = cache.object(forKey: key) {
            return ThumbnailResult(image: hit, isDegraded: false)
        }

        let options = makeThumbnailOptions(
            networkAllowed: networkPolicy.isNetworkAccessAllowed,
            workload: workload
        )
        if let progress = networkPolicy.progressHandler {
            options.progressHandler = { fraction, _, _, _ in
                progress(fraction)
            }
        }

        let result = try await requestSingleImage(
            asset: resolved.asset.asset,
            targetSize: targetPixelSize,
            contentMode: contentMode.photoKitMode,
            options: options
        )

        try Task.checkCancellation()
        let endState = permissions.currentState()
        guard endState.permissions.canRead else {
            throw DeviceMediaError.permissionDenied(readAccess: endState.permissions.readAccess)
        }
        guard endState.visibilityRevision == visibilityRevision else {
            throw CancellationError()
        }
        if workload != .interactive || endState.permissions.readAccess == .limited {
            let stillVisible = try await runCancellableOffMain(on: fetchQueue) { cancel in
                try cancel.throwIfCancelled()
                return self.fetchSinglePHAssetSync(
                    localIdentifier: localIdentifier,
                    includeHiddenAssets: includeHiddenAssets,
                    includeCloudSharedAssets: includeCloudSharedAssets
                ) != nil
            }
            guard stillVisible else {
                throw DeviceMediaError.notVisible(localIdentifier: localIdentifier)
            }
            try Task.checkCancellation()
            try permissions.requireReadAccess(revision: visibilityRevision)
        }

        if !result.isDegraded {
            cache.setObject(result.image, forKey: key, cost: estimateCostBytes(result.image))
        }
        return result
    }

    public func loadDisplayImageData(
        localIdentifier: String,
        version: PHImageRequestOptionsVersion = .current,
        networkPolicy: MediaNetworkPolicy = .allowNetwork(),
        includeHiddenAssets: Bool = false,
        includeCloudSharedAssets: Bool = false
    ) async throws -> ViewerImageData {
        let phAsset = try await fetchViewerAsset(
            localIdentifier: localIdentifier,
            includeHiddenAssets: includeHiddenAssets,
            includeCloudSharedAssets: includeCloudSharedAssets
        )

        let options = PHImageRequestOptions()
        options.version = version
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = networkPolicy.isNetworkAccessAllowed
        if let progress = networkPolicy.progressHandler {
            options.progressHandler = { fraction, _, _, _ in
                progress(fraction)
            }
        }

        let bridge = ImageRequestBridge<ViewerImageData>()
        let output = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<ViewerImageData, Error>) in
                if bridge.installContinuationOrFailIfCancelled(continuation) {
                    return
                }
                let requestId = imageManager.requestImageDataAndOrientation(
                    for: phAsset.asset,
                    options: options
                ) { data, uti, orientation, info in
                    if let error = Self.extractTerminalInfoError(info) {
                        bridge.complete(.failure(error))
                        return
                    }
                    if let data, !data.isEmpty {
                        bridge.complete(
                            .success(
                                ViewerImageData(
                                    data: data,
                                    uniformTypeIdentifier: uti,
                                    orientation: orientation
                                )
                            )
                        )
                        return
                    }
                    if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                        bridge.complete(.failure(DeviceMediaError.networkRequired))
                        return
                    }
                    bridge.complete(
                        .failure(
                            DeviceMediaError.resourceMissing(
                                localIdentifier: localIdentifier,
                                rendition: "displayImageData"
                            )
                        )
                    )
                }
                if let cancelId = bridge.attachRequestId(requestId) {
                    imageManager.cancelImageRequest(cancelId)
                }
            }
        } onCancel: {
            if let cancelId = bridge.cancel() {
                imageManager.cancelImageRequest(cancelId)
            }
        }

        _ = try await fetchViewerAsset(
            localIdentifier: localIdentifier,
            includeHiddenAssets: includeHiddenAssets,
            includeCloudSharedAssets: includeCloudSharedAssets
        )
        return output
    }

    public func loadViewerVideo(
        localIdentifier: String,
        version: PHVideoRequestOptionsVersion = .current,
        networkPolicy: MediaNetworkPolicy = .allowNetwork(),
        includeHiddenAssets: Bool = false,
        includeCloudSharedAssets: Bool = false
    ) async throws -> ViewerVideoAsset {
        let phAsset = try await fetchViewerAsset(
            localIdentifier: localIdentifier,
            includeHiddenAssets: includeHiddenAssets,
            includeCloudSharedAssets: includeCloudSharedAssets
        )

        let options = PHVideoRequestOptions()
        options.version = version
        options.deliveryMode = .automatic
        options.isNetworkAccessAllowed = networkPolicy.isNetworkAccessAllowed
        if let progress = networkPolicy.progressHandler {
            options.progressHandler = { fraction, _, _, _ in
                progress(fraction)
            }
        }

        let bridge = ImageRequestBridge<ViewerVideoAsset>()
        let output = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<ViewerVideoAsset, Error>) in
                if bridge.installContinuationOrFailIfCancelled(continuation) {
                    return
                }
                let requestId = imageManager.requestAVAsset(
                    forVideo: phAsset.asset,
                    options: options
                ) { avAsset, audioMix, info in
                    if let error = Self.extractTerminalInfoError(info) {
                        bridge.complete(.failure(error))
                        return
                    }
                    if let avAsset {
                        bridge.complete(
                            .success(ViewerVideoAsset(avAsset: avAsset, audioMix: audioMix))
                        )
                        return
                    }
                    if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                        bridge.complete(.failure(DeviceMediaError.networkRequired))
                        return
                    }
                    bridge.complete(
                        .failure(
                            DeviceMediaError.resourceMissing(
                                localIdentifier: localIdentifier,
                                rendition: "viewerVideo"
                            )
                        )
                    )
                }
                if let cancelId = bridge.attachRequestId(requestId) {
                    imageManager.cancelImageRequest(cancelId)
                }
            }
        } onCancel: {
            if let cancelId = bridge.cancel() {
                imageManager.cancelImageRequest(cancelId)
            }
        }

        _ = try await fetchViewerAsset(
            localIdentifier: localIdentifier,
            includeHiddenAssets: includeHiddenAssets,
            includeCloudSharedAssets: includeCloudSharedAssets
        )
        return output
    }

    public func loadViewerLivePhoto(
        localIdentifier: String,
        targetPixelSize: CGSize,
        contentMode: ThumbnailContentMode = .aspectFit,
        networkPolicy: MediaNetworkPolicy = .allowNetwork(),
        includeHiddenAssets: Bool = false,
        includeCloudSharedAssets: Bool = false
    ) async throws -> ViewerLivePhoto {
        guard Self.isValidTargetSize(targetPixelSize) else {
            throw DeviceMediaError.invalidInput(reason: "Invalid target pixel size")
        }
        let phAsset = try await fetchViewerAsset(
            localIdentifier: localIdentifier,
            includeHiddenAssets: includeHiddenAssets,
            includeCloudSharedAssets: includeCloudSharedAssets
        )

        let options = PHLivePhotoRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = networkPolicy.isNetworkAccessAllowed
        if let progress = networkPolicy.progressHandler {
            options.progressHandler = { fraction, _, _, _ in
                progress(fraction)
            }
        }

        let bridge = ImageRequestBridge<ViewerLivePhoto>()
        let output = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<ViewerLivePhoto, Error>) in
                if bridge.installContinuationOrFailIfCancelled(continuation) {
                    return
                }
                let requestId = imageManager.requestLivePhoto(
                    for: phAsset.asset,
                    targetSize: targetPixelSize,
                    contentMode: contentMode.photoKitMode,
                    options: options
                ) { livePhoto, info in
                    if let error = Self.extractTerminalInfoError(info) {
                        bridge.complete(.failure(error))
                        return
                    }
                    if let livePhoto {
                        bridge.complete(.success(ViewerLivePhoto(livePhoto: livePhoto)))
                        return
                    }
                    if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                        bridge.complete(.failure(DeviceMediaError.networkRequired))
                        return
                    }
                    bridge.complete(
                        .failure(
                            DeviceMediaError.incompleteLivePhotoPair(
                                localIdentifier: localIdentifier
                            )
                        )
                    )
                }
                if let cancelId = bridge.attachRequestId(requestId) {
                    imageManager.cancelImageRequest(cancelId)
                }
            }
        } onCancel: {
            if let cancelId = bridge.cancel() {
                imageManager.cancelImageRequest(cancelId)
            }
        }

        _ = try await fetchViewerAsset(
            localIdentifier: localIdentifier,
            includeHiddenAssets: includeHiddenAssets,
            includeCloudSharedAssets: includeCloudSharedAssets
        )
        return output
    }

    private func fetchViewerAsset(
        localIdentifier: String,
        includeHiddenAssets: Bool,
        includeCloudSharedAssets: Bool
    ) async throws -> SendablePHAsset {
        try permissions.requireReadAccess()
        return try await runCancellableOffMain(on: fetchQueue) { cancel in
            try cancel.throwIfCancelled()
            guard
                let asset = self.fetchSinglePHAssetSync(
                    localIdentifier: localIdentifier,
                    includeHiddenAssets: includeHiddenAssets,
                    includeCloudSharedAssets: includeCloudSharedAssets
                )
            else {
                throw DeviceMediaError.notVisible(localIdentifier: localIdentifier)
            }
            return SendablePHAsset(asset)
        }
    }

    private func fetchSinglePHAssetSync(
        localIdentifier: String,
        includeHiddenAssets: Bool,
        includeCloudSharedAssets: Bool
    ) -> PHAsset? {
        let fetchOptions = Self.makeAssetLookupOptions(
            includeHiddenAssets: includeHiddenAssets,
            includeCloudSharedAssets: includeCloudSharedAssets
        )
        guard
            let asset = PHAsset.fetchAssets(
                withLocalIdentifiers: [localIdentifier],
                options: fetchOptions
            ).firstObject
        else {
            return nil
        }
        if !includeHiddenAssets && asset.isHidden { return nil }
        if !includeCloudSharedAssets && asset.sourceType.contains(.typeCloudShared) { return nil }
        return asset
    }

    private func requestSingleImage(
        asset: PHAsset,
        targetSize: CGSize,
        contentMode: PHImageContentMode,
        options: PHImageRequestOptions
    ) async throws -> ThumbnailResult {
        let awaitsBetter = options.deliveryMode == .opportunistic
        let bridge = ImageRequestBridge<ThumbnailResult>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<ThumbnailResult, Error>) in
                if bridge.installContinuationOrFailIfCancelled(continuation) {
                    return
                }
                let requestId = imageManager.requestImage(
                    for: asset,
                    targetSize: targetSize,
                    contentMode: contentMode,
                    options: options
                ) { image, info in
                    if let error = Self.extractTerminalInfoError(info) {
                        bridge.complete(.failure(error))
                        return
                    }
                    if let image {
                        let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                        let result = ThumbnailResult(image: image, isDegraded: isDegraded)
                        if awaitsBetter && isDegraded {
                            bridge.hold(result)
                        } else {
                            bridge.complete(.success(result))
                        }
                        return
                    }
                    if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                        bridge.complete(.failure(DeviceMediaError.networkRequired))
                        return
                    }
                    bridge.complete(
                        .failure(
                            DeviceMediaError.resourceMissing(
                                localIdentifier: asset.localIdentifier,
                                rendition: "thumbnail"
                            )
                        )
                    )
                }
                if let cancelId = bridge.attachRequestId(requestId) {
                    imageManager.cancelImageRequest(cancelId)
                }
            }
        } onCancel: {
            if let cancelId = bridge.cancel() {
                imageManager.cancelImageRequest(cancelId)
            }
        }
    }

    private func makeThumbnailOptions(
        networkAllowed: Bool, workload: MediaWorkload = .interactive
    ) -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.deliveryMode =
            workload == .interactive && !networkAllowed ? .opportunistic : .highQualityFormat
        options.resizeMode = .fast
        options.isSynchronous = false
        options.isNetworkAccessAllowed = networkAllowed
        return options
    }

    private func fetchPHAssetsSync(
        localIdentifiers: [String],
        includeHiddenAssets: Bool,
        includeCloudSharedAssets: Bool
    ) -> [PHAsset] {
        let fetchOptions = Self.makeAssetLookupOptions(
            includeHiddenAssets: includeHiddenAssets,
            includeCloudSharedAssets: includeCloudSharedAssets
        )
        let result = PHAsset.fetchAssets(
            withLocalIdentifiers: localIdentifiers,
            options: fetchOptions
        )
        var assets: [PHAsset] = []
        assets.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            if !includeHiddenAssets && asset.isHidden { return }
            if !includeCloudSharedAssets && asset.sourceType.contains(.typeCloudShared) { return }
            assets.append(asset)
        }
        return assets
    }

    private static func makeAssetLookupOptions(
        includeHiddenAssets: Bool,
        includeCloudSharedAssets: Bool
    ) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        options.includeHiddenAssets = includeHiddenAssets
        options.includeAssetSourceTypes =
            includeCloudSharedAssets ? [.typeUserLibrary, .typeCloudShared] : [.typeUserLibrary]
        return options
    }

    private static func isValidTargetSize(_ size: CGSize) -> Bool {
        if size == PHImageManagerMaximumSize { return true }
        return size.width > 0 && size.width < CGFloat(Int.max)
            && size.height > 0 && size.height < CGFloat(Int.max)
    }

    private func cacheKey(
        localIdentifier: String,
        revisionStamp: String,
        visibilityRevision: UInt64,
        isHidden: Bool,
        isCloudShared: Bool,
        size: CGSize,
        mode: ThumbnailContentMode
    ) -> NSString {
        let modeCode = mode == .aspectFill ? "fill" : "fit"
        let hiddenFlag = isHidden ? 1 : 0
        let sharedFlag = isCloudShared ? 1 : 0
        return "\(localIdentifier)|v\(visibilityRevision)|h\(hiddenFlag)|s\(sharedFlag)|"
            + "\(revisionStamp)|\(Int(size.width))x\(Int(size.height))|\(modeCode)" as NSString
    }

    private func estimateCostBytes(_ image: UIImage) -> Int {
        guard let cgImage = image.cgImage else {
            return Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        }
        return cgImage.bytesPerRow * cgImage.height
    }

    private static func extractTerminalInfoError(_ info: [AnyHashable: Any]?) -> DeviceMediaError? {
        if (info?[PHImageCancelledKey] as? Bool) == true {
            return .cancelled
        }
        if let error = info?[PHImageErrorKey] as? Error {
            return DeviceMediaError.map(error)
        }
        return nil
    }
}

private final class SendablePHAsset: @unchecked Sendable {
    let asset: PHAsset

    init(_ asset: PHAsset) {
        self.asset = asset
    }
}

// PhotoKit may skip callbacks on cancellation.
private final class ImageRequestBridge<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var requestId: PHImageRequestID?
    private var held: Value?
    private var cancelled = false
    private var completed = false

    func installContinuationOrFailIfCancelled(
        _ continuation: CheckedContinuation<Value, Error>
    ) -> Bool {
        lock.lock()
        if cancelled {
            completed = true
            lock.unlock()
            continuation.resume(throwing: DeviceMediaError.cancelled)
            return true
        }
        self.continuation = continuation
        lock.unlock()
        return false
    }

    func attachRequestId(_ id: PHImageRequestID) -> PHImageRequestID? {
        lock.lock()
        requestId = id
        let shouldCancelNow = cancelled
        lock.unlock()
        return shouldCancelNow ? id : nil
    }

    func hold(_ value: Value) {
        lock.lock()
        if !completed {
            held = value
        }
        lock.unlock()
    }

    func cancel() -> PHImageRequestID? {
        lock.lock()
        cancelled = true
        let id = requestId
        let pending: CheckedContinuation<Value, Error>?
        if !completed {
            completed = true
            pending = continuation
            continuation = nil
            held = nil
        } else {
            pending = nil
        }
        lock.unlock()

        pending?.resume(throwing: DeviceMediaError.cancelled)
        return id
    }

    func complete(_ result: Result<Value, Error>) {
        lock.lock()
        guard !completed, let pending = continuation else {
            lock.unlock()
            return
        }
        completed = true
        continuation = nil
        let preview = held
        held = nil
        lock.unlock()

        switch result {
        case .failure(DeviceMediaError.networkRequired),
            .failure(DeviceMediaError.cloudNetworkUnavailable):
            if let preview { return pending.resume(returning: preview) }
        default:
            break
        }
        pending.resume(with: result)
    }
}

final class AsyncConcurrencyGate: @unchecked Sendable {
    private final class WaiterSlot: @unchecked Sendable {
        enum State {
            case pending
            case waiting(CheckedContinuation<Void, Error>)
            case granted
            case cancelled(DeviceMediaError)
        }

        var state: State = .pending
    }

    private let lock = NSLock()
    private let limit: Int
    private var active = 0
    private var waiters: [WaiterSlot] = []

    init(limit: Int) {
        self.limit = limit
    }

    func acquire(externalCancel: StreamCancellationController? = nil) async throws {
        let slot = WaiterSlot()
        let externalHookId = externalCancel?.register { [weak self] reason in
            self?.cancelSlot(slot, reason: reason)
        }
        defer {
            if let externalHookId {
                externalCancel?.unregister(externalHookId)
            }
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                switch slot.state {
                case .cancelled(let reason):
                    lock.unlock()
                    continuation.resume(throwing: reason)
                    return
                case .pending:
                    if Task.isCancelled {
                        slot.state = .cancelled(.cancelled)
                        lock.unlock()
                        continuation.resume(throwing: DeviceMediaError.cancelled)
                        return
                    }
                    if active < limit {
                        active += 1
                        slot.state = .granted
                        lock.unlock()
                        continuation.resume()
                        return
                    }
                    slot.state = .waiting(continuation)
                    waiters.append(slot)
                    lock.unlock()
                case .waiting, .granted:
                    lock.unlock()
                }
            }
        } onCancel: {
            cancelSlot(slot, reason: .cancelled)
        }
    }

    private func cancelSlot(_ slot: WaiterSlot, reason: DeviceMediaError) {
        lock.lock()
        let pendingContinuation: CheckedContinuation<Void, Error>?
        switch slot.state {
        case .pending:
            slot.state = .cancelled(reason)
            pendingContinuation = nil
        case .waiting(let continuation):
            slot.state = .cancelled(reason)
            if let index = waiters.firstIndex(where: { $0 === slot }) {
                waiters.remove(at: index)
            }
            pendingContinuation = continuation
        case .granted, .cancelled:
            pendingContinuation = nil
        }
        lock.unlock()
        pendingContinuation?.resume(throwing: reason)
    }

    func release() {
        lock.lock()
        var nextContinuation: CheckedContinuation<Void, Error>?
        while !waiters.isEmpty {
            let slot = waiters.removeFirst()
            if case .waiting(let continuation) = slot.state {
                slot.state = .granted
                nextContinuation = continuation
                break
            }
        }
        if nextContinuation == nil {
            active = max(0, active - 1)
        }
        lock.unlock()
        nextContinuation?.resume()
    }
}
