import Foundation
import Photos

public enum MediaRendition: String, Sendable, Codable, Hashable {
    case currentVisible
    case originalUnadjusted
    case legacyCompatLiveVideo
    case rawCompanion
}

public enum MediaNetworkPolicy: Sendable {
    case localOnly
    case allowNetwork(onProgress: (@Sendable (Double) -> Void)? = nil)

    public var isNetworkAccessAllowed: Bool {
        switch self {
        case .localOnly: return false
        case .allowNetwork: return true
        }
    }

    var progressHandler: (@Sendable (Double) -> Void)? {
        switch self {
        case .localOnly: return nil
        case .allowNetwork(let handler): return handler
        }
    }
}

public struct StreamedResourceResult: Sendable, Hashable {
    public let asset: DeviceAsset
    public let assetOriginalFilename: String?
    public let resolvedRendition: ResolvedMediaRendition
    public let resourceKind: AssetResourceKind
    public let originalFilename: String
    public let uniformTypeIdentifier: String
    public let byteCount: Int64

    public init(
        asset: DeviceAsset,
        resolvedRendition: ResolvedMediaRendition,
        resourceKind: AssetResourceKind,
        originalFilename: String,
        uniformTypeIdentifier: String,
        byteCount: Int64,
        assetOriginalFilename: String? = nil
    ) {
        self.asset = asset
        self.assetOriginalFilename = assetOriginalFilename
        self.resolvedRendition = resolvedRendition
        self.resourceKind = resourceKind
        self.originalFilename = originalFilename
        self.uniformTypeIdentifier = uniformTypeIdentifier
        self.byteCount = byteCount
    }
}

public struct StreamedLivePhotoResult: Sendable, Hashable {
    public let asset: DeviceAsset
    public let assetOriginalFilename: String?
    public let resolvedRendition: ResolvedMediaRendition
    public let stillFilename: String
    public let stillUniformTypeIdentifier: String
    public let stillBytes: Int64
    public let videoFilename: String
    public let videoUniformTypeIdentifier: String
    public let videoBytes: Int64

    public init(
        asset: DeviceAsset,
        resolvedRendition: ResolvedMediaRendition,
        stillFilename: String,
        stillUniformTypeIdentifier: String,
        stillBytes: Int64,
        videoFilename: String,
        videoUniformTypeIdentifier: String,
        videoBytes: Int64,
        assetOriginalFilename: String? = nil
    ) {
        self.asset = asset
        self.assetOriginalFilename = assetOriginalFilename
        self.resolvedRendition = resolvedRendition
        self.stillFilename = stillFilename
        self.stillUniformTypeIdentifier = stillUniformTypeIdentifier
        self.stillBytes = stillBytes
        self.videoFilename = videoFilename
        self.videoUniformTypeIdentifier = videoUniformTypeIdentifier
        self.videoBytes = videoBytes
    }
}

public struct ExportRequestOptions: Sendable {
    public let scope: AccessScopeId
    public let workload: MediaWorkload
    public let rendition: MediaRendition
    public let allowOriginalPairFallback: Bool
    public let includePairedLiveVideo: Bool
    public let includeHiddenAssets: Bool
    public let includeCloudSharedAssets: Bool
    public let networkPolicy: MediaNetworkPolicy
    public let diagnostics: (@Sendable (ExportDiagnosticEvent) -> Void)?

    public init(
        scope: AccessScopeId = .loggedOut,
        workload: MediaWorkload = .interactive,
        rendition: MediaRendition = .currentVisible,
        allowOriginalPairFallback: Bool = true,
        includePairedLiveVideo: Bool = true,
        includeHiddenAssets: Bool = false,
        includeCloudSharedAssets: Bool = false,
        networkPolicy: MediaNetworkPolicy = .localOnly,
        diagnostics: (@Sendable (ExportDiagnosticEvent) -> Void)? = nil
    ) {
        self.scope = scope
        self.workload = workload
        self.rendition = rendition
        self.allowOriginalPairFallback = allowOriginalPairFallback
        self.includePairedLiveVideo = includePairedLiveVideo
        self.includeHiddenAssets = includeHiddenAssets
        self.includeCloudSharedAssets = includeCloudSharedAssets
        self.networkPolicy = networkPolicy
        self.diagnostics = diagnostics
    }
}

public final class ResourceAcquisition: @unchecked Sendable {
    private let stagingArea: StagingArea
    private let permissions: MediaPermissionManager
    private let coordinator: ExportCoordinator
    private let lookupQueue = DispatchQueue(
        label: "io.ente.devicemedia.acquisition.lookup",
        qos: .utility
    )

    public init(
        stagingArea: StagingArea,
        permissions: MediaPermissionManager,
        maxConcurrentInteractiveExports: Int = 3,
        maxConcurrentBackgroundExports: Int = 2,
        maxConcurrentAIExports: Int = 1
    ) {
        self.stagingArea = stagingArea
        self.permissions = permissions
        self.coordinator = ExportCoordinator(
            stagingArea: stagingArea,
            permissions: permissions,
            lookupQueue: lookupQueue,
            maxInteractive: maxConcurrentInteractiveExports,
            maxBackground: maxConcurrentBackgroundExports,
            maxAI: maxConcurrentAIExports
        )
    }

    public func retireScope(_ scope: AccessScopeId) async {
        await coordinator.retireScope(scope)
    }

    /// Cancels all background/AI work on this instance. Cancel its Task to stop one job.
    public func cancelBackgroundWork() async {
        await coordinator.cancelBackgroundWork()
    }

    public func withExportLease<T: Sendable>(
        localIdentifier: String,
        options: ExportRequestOptions = ExportRequestOptions(),
        _ body: (AssetLease) async throws -> T
    ) async throws -> T {
        let lease = try await acquireToLease(localIdentifier: localIdentifier, options: options)
        defer { lease.release() }
        return try await body(lease)
    }

    public func acquireToLease(
        localIdentifier: String,
        options: ExportRequestOptions = ExportRequestOptions()
    ) async throws -> AssetLease {
        let startState = permissions.currentState()
        guard startState.permissions.canRead else {
            throw DeviceMediaError.permissionDenied(readAccess: startState.permissions.readAccess)
        }
        let effectiveNetworkPolicy: MediaNetworkPolicy =
            options.workload.allowsNetworkByPolicy ? options.networkPolicy : .localOnly
        // Capture epochs before lookup so concurrent retirement or expiry rejects admission.
        let admission = await coordinator.captureAdmissionEpochs(scope: options.scope)

        let selection = try await resolveSelection(
            localIdentifier: localIdentifier,
            options: options,
            includePairedLiveVideo: options.includePairedLiveVideo
        )

        let key = ExportKey(
            scope: options.scope,
            localIdentifier: localIdentifier,
            sourceRevision: selection.snapshot.revisionStamp,
            rendition: options.rendition,
            allowOriginalPairFallback: options.allowOriginalPairFallback,
            includePairedLiveVideo: options.includePairedLiveVideo,
            includeHiddenAssets: options.includeHiddenAssets,
            includeCloudSharedAssets: options.includeCloudSharedAssets,
            resolvedKinds: selection.resources.map { AssetResourceKind(photoKitType: $0.type) }
        )

        return try await coordinator.acquire(
            key: key,
            selection: selection,
            workload: options.workload,
            networkPolicy: effectiveNetworkPolicy,
            diagnostics: options.diagnostics,
            expectedScopeEpoch: admission.scopeEpoch,
            expectedBackgroundEpoch: admission.backgroundEpoch
        )
    }

    public func streamResource(
        localIdentifier: String,
        options: ExportRequestOptions = ExportRequestOptions(),
        onChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws -> StreamedResourceResult {
        let startState = permissions.currentState()
        guard startState.permissions.canRead else {
            throw DeviceMediaError.permissionDenied(readAccess: startState.permissions.readAccess)
        }
        let effectiveNetworkPolicy: MediaNetworkPolicy =
            options.workload.allowsNetworkByPolicy ? options.networkPolicy : .localOnly

        return try await coordinator.runGovernedStream(
            scope: options.scope,
            workload: options.workload
        ) { streamCancel in
            try streamCancel.throwIfCancelled()
            let selection = try await self.resolveSelection(
                localIdentifier: localIdentifier,
                options: options,
                includePairedLiveVideo: false
            )
            guard let resource = selection.resources.first else {
                throw DeviceMediaError.resourceMissing(
                    localIdentifier: localIdentifier,
                    rendition: options.rendition.rawValue
                )
            }

            let opId = UUID()
            let startTime = Date()
            let resourceKind = AssetResourceKind(photoKitType: resource.type)
            do {
                let bytes = try await Self.streamSingleResource(
                    resource: resource,
                    networkPolicy: effectiveNetworkPolicy,
                    externalCancel: streamCancel,
                    onChunk: onChunk
                )
                guard bytes > 0 else {
                    throw DeviceMediaError.emptyResource
                }
                try await self.verifyPostReadAccessAndConsistency(
                    localIdentifier: localIdentifier,
                    expectedRevisionStamp: selection.snapshot.revisionStamp,
                    options: options
                )
                try streamCancel.throwIfCancelled()
                options.diagnostics?(
                    ExportDiagnosticEvent(
                        operationId: opId,
                        workload: options.workload,
                        stage: "stream",
                        resourceKind: resourceKind,
                        attempt: 1,
                        outcome: "succeeded",
                        elapsedMillis: Int64(Date().timeIntervalSince(startTime) * 1000)
                    )
                )
                return StreamedResourceResult(
                    asset: selection.snapshot,
                    resolvedRendition: selection.resolvedRendition,
                    resourceKind: resourceKind,
                    originalFilename: resource.originalFilename,
                    uniformTypeIdentifier: resource.uniformTypeIdentifier,
                    byteCount: bytes,
                    assetOriginalFilename: selection.assetOriginalFilename
                )
            } catch {
                let mapped = DeviceMediaError.map(error)
                options.diagnostics?(
                    ExportDiagnosticEvent(
                        operationId: opId,
                        workload: options.workload,
                        stage: "stream",
                        resourceKind: resourceKind,
                        attempt: 1,
                        outcome: "failed",
                        errorDomain: mapped.errorDomainForDiagnostics,
                        errorCode: mapped.errorCodeForDiagnostics,
                        elapsedMillis: Int64(Date().timeIntervalSince(startTime) * 1000)
                    )
                )
                throw mapped
            }
        }
    }

    public func streamLivePhotoPair(
        localIdentifier: String,
        options: ExportRequestOptions = ExportRequestOptions(),
        onStillChunk: @escaping @Sendable (Data) throws -> Void,
        onPairedVideoChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws -> StreamedLivePhotoResult {
        let startState = permissions.currentState()
        guard startState.permissions.canRead else {
            throw DeviceMediaError.permissionDenied(readAccess: startState.permissions.readAccess)
        }
        let effectiveNetworkPolicy: MediaNetworkPolicy =
            options.workload.allowsNetworkByPolicy ? options.networkPolicy : .localOnly

        return try await coordinator.runGovernedStream(
            scope: options.scope,
            workload: options.workload
        ) { streamCancel in
            try streamCancel.throwIfCancelled()
            let selection = try await self.resolveSelection(
                localIdentifier: localIdentifier,
                options: options,
                includePairedLiveVideo: true
            )
            guard selection.resources.count == 2 else {
                throw DeviceMediaError.incompleteLivePhotoPair(localIdentifier: localIdentifier)
            }
            let stillResource = selection.resources[0]
            let videoResource = selection.resources[1]
            let stillBytes = try await Self.streamSingleResource(
                resource: stillResource,
                networkPolicy: effectiveNetworkPolicy,
                externalCancel: streamCancel,
                onChunk: onStillChunk
            )
            guard stillBytes > 0 else { throw DeviceMediaError.emptyResource }

            let videoBytes = try await Self.streamSingleResource(
                resource: videoResource,
                networkPolicy: effectiveNetworkPolicy,
                externalCancel: streamCancel,
                onChunk: onPairedVideoChunk
            )
            guard videoBytes > 0 else { throw DeviceMediaError.emptyResource }

            try await self.verifyPostReadAccessAndConsistency(
                localIdentifier: localIdentifier,
                expectedRevisionStamp: selection.snapshot.revisionStamp,
                options: options
            )
            try streamCancel.throwIfCancelled()
            return StreamedLivePhotoResult(
                asset: selection.snapshot,
                resolvedRendition: selection.resolvedRendition,
                stillFilename: stillResource.originalFilename,
                stillUniformTypeIdentifier: stillResource.uniformTypeIdentifier,
                stillBytes: stillBytes,
                videoFilename: videoResource.originalFilename,
                videoUniformTypeIdentifier: videoResource.uniformTypeIdentifier,
                videoBytes: videoBytes,
                assetOriginalFilename: selection.assetOriginalFilename
            )
        }
    }

    private func resolveSelection(
        localIdentifier: String,
        options: ExportRequestOptions,
        includePairedLiveVideo: Bool
    ) async throws -> ResolvedResourceSelection {
        try await runCancellableOffMain(on: lookupQueue) { cancel in
            try cancel.throwIfCancelled()
            guard
                let asset = Self.fetchFilteredPHAssetSync(
                    localIdentifier: localIdentifier,
                    includeHiddenAssets: options.includeHiddenAssets,
                    includeCloudSharedAssets: options.includeCloudSharedAssets
                )
            else {
                throw DeviceMediaError.notVisible(localIdentifier: localIdentifier)
            }
            let snapshot = DeviceAsset(asset: asset)
            let resources = PHAssetResource.assetResources(for: asset)
            let (selected, resolvedRendition) = try Self.selectResources(
                for: asset,
                snapshot: snapshot,
                resources: resources,
                rendition: options.rendition,
                allowOriginalPairFallback: options.allowOriginalPairFallback,
                includePairedLiveVideo: includePairedLiveVideo
            )
            return ResolvedResourceSelection(
                snapshot: snapshot,
                assetOriginalFilename: AssetDetails.originalFilename(in: resources),
                resources: selected,
                resolvedRendition: resolvedRendition
            )
        }
    }

    private func verifyPostReadAccessAndConsistency(
        localIdentifier: String,
        expectedRevisionStamp: String,
        options: ExportRequestOptions
    ) async throws {
        let endState = permissions.currentState()
        guard endState.permissions.canRead else {
            throw DeviceMediaError.permissionDenied(readAccess: endState.permissions.readAccess)
        }
        let observedAfter: DeviceAsset? = try await runCancellableOffMain(on: lookupQueue) {
            cancel in
            try cancel.throwIfCancelled()
            return Self.fetchFilteredPHAssetSync(
                localIdentifier: localIdentifier,
                includeHiddenAssets: options.includeHiddenAssets,
                includeCloudSharedAssets: options.includeCloudSharedAssets
            ).map(DeviceAsset.init(asset:))
        }
        guard let observedAfter else {
            throw DeviceMediaError.notVisible(localIdentifier: localIdentifier)
        }
        guard observedAfter.revisionStamp == expectedRevisionStamp else {
            throw DeviceMediaError.assetModifiedDuringRead(localIdentifier: localIdentifier)
        }
    }

    static func fetchFilteredPHAssetSync(
        localIdentifier: String,
        includeHiddenAssets: Bool,
        includeCloudSharedAssets: Bool
    ) -> PHAsset? {
        let fetchOptions = PHFetchOptions()
        fetchOptions.includeAllBurstAssets = true
        fetchOptions.includeHiddenAssets = includeHiddenAssets
        fetchOptions.includeAssetSourceTypes =
            includeCloudSharedAssets ? [.typeUserLibrary, .typeCloudShared] : [.typeUserLibrary]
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

    static func selectResources(
        for asset: PHAsset,
        snapshot: DeviceAsset,
        resources: [PHAssetResource],
        rendition: MediaRendition,
        allowOriginalPairFallback: Bool,
        includePairedLiveVideo: Bool
    ) throws -> ([PHAssetResource], ResolvedMediaRendition) {
        switch rendition {
        case .legacyCompatLiveVideo:
            guard let paired = firstResource(in: resources, matching: [.pairedVideo]) else {
                throw DeviceMediaError.incompleteLivePhotoPair(
                    localIdentifier: asset.localIdentifier
                )
            }
            return ([paired], .legacyCompatLiveVideo)

        case .rawCompanion:
            let rawPreferred = resources.first(where: {
                $0.type == .alternatePhoto
                    && AssetResourceDescriptor.detectRawImage(uti: $0.uniformTypeIdentifier)
            })
            let rawPrimary = resources.first(where: {
                $0.type == .photo
                    && AssetResourceDescriptor.detectRawImage(uti: $0.uniformTypeIdentifier)
            })
            guard let raw = rawPreferred ?? rawPrimary else {
                throw DeviceMediaError.renditionUnavailable(rendition: rendition.rawValue)
            }
            return ([raw], .rawCompanion)

        case .originalUnadjusted:
            return try selectOriginalResources(
                for: asset,
                snapshot: snapshot,
                resources: resources,
                includePairedLiveVideo: includePairedLiveVideo
            )

        case .currentVisible:
            if snapshot.mediaType == .livePhoto && includePairedLiveVideo {
                return try selectCurrentLivePhotoPair(
                    for: asset,
                    resources: resources,
                    allowOriginalPairFallback: allowOriginalPairFallback
                )
            }
            let primaryOrder: [PHAssetResourceType] =
                asset.mediaType == .video
                ? [.fullSizeVideo, .video]
                : [.fullSizePhoto, .photo, .alternatePhoto]
            guard let primary = firstResource(in: resources, matching: primaryOrder) else {
                throw DeviceMediaError.resourceMissing(
                    localIdentifier: asset.localIdentifier,
                    rendition: rendition.rawValue
                )
            }
            let isEditedOutput = primary.type == .fullSizePhoto || primary.type == .fullSizeVideo
            return ([primary], isEditedOutput ? .currentVisible : .originalUnadjusted)
        }
    }

    private static func selectOriginalResources(
        for asset: PHAsset,
        snapshot: DeviceAsset,
        resources: [PHAssetResource],
        includePairedLiveVideo: Bool
    ) throws -> ([PHAssetResource], ResolvedMediaRendition) {
        let primaryOrder: [PHAssetResourceType] =
            asset.mediaType == .video ? [.video] : [.photo, .alternatePhoto]
        guard let primary = firstResource(in: resources, matching: primaryOrder) else {
            throw DeviceMediaError.resourceMissing(
                localIdentifier: asset.localIdentifier,
                rendition: MediaRendition.originalUnadjusted.rawValue
            )
        }
        if snapshot.mediaType == .livePhoto && includePairedLiveVideo {
            guard let paired = firstResource(in: resources, matching: [.pairedVideo]) else {
                throw DeviceMediaError.incompleteLivePhotoPair(
                    localIdentifier: asset.localIdentifier
                )
            }
            return ([primary, paired], .originalUnadjusted)
        }
        return ([primary], .originalUnadjusted)
    }

    private static func selectCurrentLivePhotoPair(
        for asset: PHAsset,
        resources: [PHAssetResource],
        allowOriginalPairFallback: Bool
    ) throws -> ([PHAssetResource], ResolvedMediaRendition) {
        let renderedStill = firstResource(in: resources, matching: [.fullSizePhoto])
        let renderedVideo = firstResource(in: resources, matching: [.fullSizePairedVideo])
        if let renderedStill, let renderedVideo {
            return ([renderedStill, renderedVideo], .currentVisible)
        }

        let originalStill = firstResource(in: resources, matching: [.photo, .alternatePhoto])
        let originalVideo = firstResource(in: resources, matching: [.pairedVideo])

        if renderedStill == nil && renderedVideo == nil {
            guard let originalStill, let originalVideo else {
                throw DeviceMediaError.incompleteLivePhotoPair(
                    localIdentifier: asset.localIdentifier
                )
            }
            return ([originalStill, originalVideo], .originalUnadjusted)
        }

        if allowOriginalPairFallback, let originalStill, let originalVideo {
            return ([originalStill, originalVideo], .originalFallbackForPartialEdit)
        }
        throw DeviceMediaError.renditionUnavailable(rendition: "currentVisibleLivePhotoPair")
    }

    private static func firstResource(
        in resources: [PHAssetResource],
        matching types: [PHAssetResourceType]
    ) -> PHAssetResource? {
        for targetType in types {
            if let match = resources.first(where: { $0.type == targetType }) {
                return match
            }
        }
        return nil
    }

    static func streamSingleResource(
        resource: PHAssetResource,
        networkPolicy: MediaNetworkPolicy,
        externalCancel: StreamCancellationController? = nil,
        onChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws -> Int64 {
        let state = RequestDataState()
        let manager = PHAssetResourceManager.default()
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = networkPolicy.isNetworkAccessAllowed
        if let progress = networkPolicy.progressHandler {
            options.progressHandler = { fraction in
                progress(fraction)
            }
        }

        let cancelRegistrationId = externalCancel?.register { reason in
            if let requestId = state.requestCancel(reason: reason) {
                manager.cancelDataRequest(requestId)
            }
        }
        defer {
            if let cancelRegistrationId {
                externalCancel?.unregister(cancelRegistrationId)
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Int64, Error>) in
                if state.installContinuationOrFailIfCancelled(continuation) {
                    return
                }

                let requestId = manager.requestData(
                    for: resource,
                    options: options,
                    dataReceivedHandler: { chunk in
                        if let cancelId = state.consumeChunk(chunk, handler: onChunk) {
                            manager.cancelDataRequest(cancelId)
                        }
                    },
                    completionHandler: { error in
                        state.completeFromOS(osError: error)
                    }
                )

                if state.attachRequestId(requestId) {
                    manager.cancelDataRequest(requestId)
                }
            }
        } onCancel: {
            if let requestId = state.requestCancel(reason: .cancelled) {
                manager.cancelDataRequest(requestId)
            }
        }
    }
}

final class StreamCancellationController: @unchecked Sendable {
    private let lock = NSLock()
    private var reason: DeviceMediaError?
    private var hooks: [UUID: @Sendable (DeviceMediaError) -> Void] = [:]

    func throwIfCancelled() throws {
        lock.lock()
        let current = reason
        lock.unlock()
        if let current {
            throw current
        }
        if Task.isCancelled {
            throw DeviceMediaError.cancelled
        }
    }

    func register(_ hook: @escaping @Sendable (DeviceMediaError) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        let existingReason = reason
        if existingReason == nil {
            hooks[id] = hook
        }
        lock.unlock()
        if let existingReason {
            hook(existingReason)
        }
        return id
    }

    func unregister(_ id: UUID) {
        lock.lock()
        hooks.removeValue(forKey: id)
        lock.unlock()
    }

    func cancel(reason newReason: DeviceMediaError) {
        lock.lock()
        guard reason == nil else {
            lock.unlock()
            return
        }
        reason = newReason
        let callbacks = Array(hooks.values)
        hooks.removeAll()
        lock.unlock()

        for callback in callbacks {
            callback(newReason)
        }
    }
}

private struct ExportKey: Sendable, Hashable {
    let scope: AccessScopeId
    let localIdentifier: String
    let sourceRevision: String
    let rendition: MediaRendition
    let allowOriginalPairFallback: Bool
    let includePairedLiveVideo: Bool
    let includeHiddenAssets: Bool
    let includeCloudSharedAssets: Bool
    let resolvedKinds: [AssetResourceKind]
}

private struct ResolvedResourceSelection: @unchecked Sendable {
    let snapshot: DeviceAsset
    let assetOriginalFilename: String?
    let resources: [PHAssetResource]
    let resolvedRendition: ResolvedMediaRendition
}

private struct CompletedExportRecord: Sendable {
    let exportId: UUID
    let key: ExportKey
    let asset: DeviceAsset
    let assetOriginalFilename: String?
    let resolvedRendition: ResolvedMediaRendition
    let directoryURL: URL
    let files: [LeasedResourceFile]
    var activeLeaseIds: Set<UUID>
    var isRetired: Bool
}

private struct InFlightWaiter {
    let id: UUID
    let workload: MediaWorkload
    let onProgress: (@Sendable (Double) -> Void)?
    let continuation: CheckedContinuation<AssetLease, Error>
}

private final class InFlightExportEntry: @unchecked Sendable {
    let exportId: UUID
    let key: ExportKey
    let scopeEpoch: UInt64
    let allowsNetwork: Bool
    let streamCancel = StreamCancellationController()
    let gatePromotion = StreamCancellationController()
    var highestWorkload: MediaWorkload
    var waiters: [UUID: InFlightWaiter] = [:]
    var driverTask: Task<Void, Never>?
    var isRetired = false

    init(
        exportId: UUID,
        key: ExportKey,
        scopeEpoch: UInt64,
        allowsNetwork: Bool,
        workload: MediaWorkload
    ) {
        self.exportId = exportId
        self.key = key
        self.scopeEpoch = scopeEpoch
        self.allowsNetwork = allowsNetwork
        self.highestWorkload = workload
    }
}

private struct ActiveDirectStream {
    let id: UUID
    let scope: AccessScopeId
    let workload: MediaWorkload
    let controller: StreamCancellationController
}

private actor ExportCoordinator {
    private let stagingArea: StagingArea
    private let permissions: MediaPermissionManager
    private let lookupQueue: DispatchQueue
    private let interactiveGate: AsyncConcurrencyGate
    private let backgroundGate: AsyncConcurrencyGate
    private let aiGate: AsyncConcurrencyGate

    private var scopeEpochs: [AccessScopeId: UInt64] = [:]
    private var backgroundEpoch: UInt64 = 0
    private var completedByKey: [ExportKey: CompletedExportRecord] = [:]
    private var completedById: [UUID: CompletedExportRecord] = [:]
    private var inFlightLocal: [ExportKey: InFlightExportEntry] = [:]
    private var inFlightNetwork: [ExportKey: InFlightExportEntry] = [:]
    private var activeStreams: [UUID: ActiveDirectStream] = [:]

    init(
        stagingArea: StagingArea,
        permissions: MediaPermissionManager,
        lookupQueue: DispatchQueue,
        maxInteractive: Int,
        maxBackground: Int,
        maxAI: Int
    ) {
        self.stagingArea = stagingArea
        self.permissions = permissions
        self.lookupQueue = lookupQueue
        self.interactiveGate = AsyncConcurrencyGate(limit: max(1, maxInteractive))
        self.backgroundGate = AsyncConcurrencyGate(limit: max(1, maxBackground))
        self.aiGate = AsyncConcurrencyGate(limit: max(1, maxAI))
    }

    func retireScope(_ scope: AccessScopeId) {
        scopeEpochs[scope, default: 0] &+= 1
        expireWaiters(where: { entry, _ in entry.key.scope == scope }, error: .scopeRetired)

        for (id, stream) in activeStreams where stream.scope == scope {
            stream.controller.cancel(reason: .scopeRetired)
            activeStreams.removeValue(forKey: id)
        }

        for (id, var record) in completedById where record.key.scope == scope {
            record.isRetired = true
            completedByKey.removeValue(forKey: record.key)
            if record.activeLeaseIds.isEmpty {
                completedById.removeValue(forKey: id)
                stagingArea.removeExportDirectory(directoryURL: record.directoryURL)
            } else {
                completedById[id] = record
            }
        }
    }

    func captureAdmissionEpochs(
        scope: AccessScopeId
    ) -> (scopeEpoch: UInt64, backgroundEpoch: UInt64) {
        (scopeEpochs[scope, default: 0], backgroundEpoch)
    }

    func cancelBackgroundWork() {
        backgroundEpoch &+= 1

        expireWaiters(
            where: { _, waiter in waiter.workload != .interactive },
            error: .backgroundExpired
        )

        for (id, stream) in activeStreams where stream.workload != .interactive {
            stream.controller.cancel(reason: .backgroundExpired)
            activeStreams.removeValue(forKey: id)
        }
    }

    func runGovernedStream<T: Sendable>(
        scope: AccessScopeId,
        workload: MediaWorkload,
        operation: @escaping @Sendable (StreamCancellationController) async throws -> T
    ) async throws -> T {
        let admissionScopeEpoch = scopeEpochs[scope, default: 0]
        let admissionBackgroundEpoch = backgroundEpoch
        let streamId = UUID()
        let controller = StreamCancellationController()
        activeStreams[streamId] = ActiveDirectStream(
            id: streamId,
            scope: scope,
            workload: workload,
            controller: controller
        )
        defer {
            activeStreams.removeValue(forKey: streamId)
        }

        let gate = gateFor(workload)
        try await gate.acquire(externalCancel: controller)
        defer { gate.release() }

        guard scopeEpochs[scope, default: 0] == admissionScopeEpoch else {
            throw DeviceMediaError.scopeRetired
        }
        if workload != .interactive && backgroundEpoch != admissionBackgroundEpoch {
            throw DeviceMediaError.backgroundExpired
        }
        try controller.throwIfCancelled()
        let value = try await operation(controller)
        guard scopeEpochs[scope, default: 0] == admissionScopeEpoch else {
            throw DeviceMediaError.scopeRetired
        }
        if workload != .interactive && backgroundEpoch != admissionBackgroundEpoch {
            throw DeviceMediaError.backgroundExpired
        }
        return value
    }

    func acquire(
        key: ExportKey,
        selection: ResolvedResourceSelection,
        workload: MediaWorkload,
        networkPolicy: MediaNetworkPolicy,
        diagnostics: (@Sendable (ExportDiagnosticEvent) -> Void)?,
        expectedScopeEpoch: UInt64,
        expectedBackgroundEpoch: UInt64
    ) async throws -> AssetLease {
        guard scopeEpochs[key.scope, default: 0] == expectedScopeEpoch else {
            throw DeviceMediaError.scopeRetired
        }
        if workload != .interactive && backgroundEpoch != expectedBackgroundEpoch {
            throw DeviceMediaError.backgroundExpired
        }

        if let existing = completedByKey[key], !existing.isRetired {
            let liveState = permissions.currentState()
            if liveState.permissions.canRead {
                let observed = try await fetchLiveFilteredSnapshot(key: key)
                guard scopeEpochs[key.scope, default: 0] == expectedScopeEpoch else {
                    throw DeviceMediaError.scopeRetired
                }
                if workload != .interactive && backgroundEpoch != expectedBackgroundEpoch {
                    throw DeviceMediaError.backgroundExpired
                }
                guard let observed else {
                    throw DeviceMediaError.notVisible(localIdentifier: key.localIdentifier)
                }
                let postCheckState = permissions.currentState()
                guard postCheckState.permissions.canRead else {
                    throw DeviceMediaError.permissionDenied(
                        readAccess: postCheckState.permissions.readAccess
                    )
                }
                guard observed.revisionStamp == key.sourceRevision else {
                    throw DeviceMediaError.assetModifiedDuringRead(
                        localIdentifier: key.localIdentifier
                    )
                }
                if var latest = completedById[existing.exportId], !latest.isRetired {
                    let lease = makeLeaseHandle(for: &latest)
                    completedByKey[key] = latest
                    completedById[latest.exportId] = latest
                    return lease
                }
            }
        }

        let waiterId = UUID()
        let allowsNetwork = networkPolicy.isNetworkAccessAllowed && workload.allowsNetworkByPolicy

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<AssetLease, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: DeviceMediaError.cancelled)
                    return
                }
                if scopeEpochs[key.scope, default: 0] != expectedScopeEpoch {
                    continuation.resume(throwing: DeviceMediaError.scopeRetired)
                    return
                }

                let waiter = InFlightWaiter(
                    id: waiterId,
                    workload: workload,
                    onProgress: networkPolicy.progressHandler,
                    continuation: continuation
                )

                let existingEntry = allowsNetwork ? inFlightNetwork[key] : inFlightLocal[key]
                if let entry = existingEntry, !entry.isRetired {
                    entry.waiters[waiterId] = waiter
                    if workload == .interactive && entry.highestWorkload != .interactive {
                        entry.highestWorkload = .interactive
                        entry.gatePromotion.cancel(reason: .cancelled)
                    }
                    return
                }

                let exportId = UUID()
                let entry = InFlightExportEntry(
                    exportId: exportId,
                    key: key,
                    scopeEpoch: expectedScopeEpoch,
                    allowsNetwork: allowsNetwork,
                    workload: workload
                )
                entry.waiters[waiterId] = waiter
                if allowsNetwork {
                    inFlightNetwork[key] = entry
                } else {
                    inFlightLocal[key] = entry
                }

                entry.driverTask = Task {
                    await self.driveExport(
                        entry: entry,
                        selection: selection,
                        diagnostics: diagnostics
                    )
                }
            }
        } onCancel: {
            Task {
                await self.detachWaiter(
                    key: key,
                    allowsNetwork: allowsNetwork,
                    waiterId: waiterId
                )
            }
        }
    }

    private func detachWaiter(key: ExportKey, allowsNetwork: Bool, waiterId: UUID) {
        let entry = allowsNetwork ? inFlightNetwork[key] : inFlightLocal[key]
        guard let entry, let removed = entry.waiters.removeValue(forKey: waiterId) else { return }
        removed.continuation.resume(throwing: DeviceMediaError.cancelled)
        if entry.waiters.isEmpty {
            entry.isRetired = true
            entry.gatePromotion.cancel(reason: .cancelled)
            entry.streamCancel.cancel(reason: .cancelled)
            entry.driverTask?.cancel()
            removeInFlightEntry(entry)
        }
    }

    private func driveExport(
        entry: InFlightExportEntry,
        selection: ResolvedResourceSelection,
        diagnostics: (@Sendable (ExportDiagnosticEvent) -> Void)?
    ) async {
        let startTime = Date()
        let key = entry.key
        var allocatedDir: URL?

        // Promote queued background/AI wait to interactiveGate if an interactive waiter joins.
        var acquiredGate: AsyncConcurrencyGate?
        var slotWorkload = entry.highestWorkload
        while acquiredGate == nil {
            if Task.isCancelled {
                failInFlight(entry: entry, error: .cancelled)
                return
            }
            if entry.isRetired || scopeEpochs[key.scope, default: 0] != entry.scopeEpoch {
                failInFlight(entry: entry, error: .scopeRetired)
                return
            }
            slotWorkload = entry.highestWorkload
            let gate = gateFor(slotWorkload)
            do {
                try await gate.acquire(
                    externalCancel: slotWorkload == .interactive ? nil : entry.gatePromotion
                )
                acquiredGate = gate
            } catch {
                if !entry.isRetired,
                    scopeEpochs[key.scope, default: 0] == entry.scopeEpoch,
                    !Task.isCancelled,
                    slotWorkload != .interactive,
                    entry.highestWorkload == .interactive
                {
                    continue
                }
                failInFlight(entry: entry, error: DeviceMediaError.map(error))
                return
            }
        }
        defer { acquiredGate?.release() }

        do {
            try Task.checkCancellation()
            guard !entry.isRetired, scopeEpochs[key.scope, default: 0] == entry.scopeEpoch else {
                throw DeviceMediaError.scopeRetired
            }

            let dirURL = try await stagingArea.allocateExportDirectory(exportId: entry.exportId)
            allocatedDir = dirURL

            var leasedFiles: [LeasedResourceFile] = []
            leasedFiles.reserveCapacity(selection.resources.count)
            let componentWeight = 1.0 / Double(max(1, selection.resources.count))
            let headroomTracker = LockedByteAccumulator()

            for (index, resource) in selection.resources.enumerated() {
                try Task.checkCancellation()
                guard !entry.isRetired, scopeEpochs[key.scope, default: 0] == entry.scopeEpoch
                else {
                    throw DeviceMediaError.scopeRetired
                }
                let kind = AssetResourceKind(photoKitType: resource.type)
                let ext = StagingArea.boundedExtension(from: resource.originalFilename)
                let fileName =
                    ext.isEmpty ? "\(index)_\(kind.rawValue)" : "\(index)_\(kind.rawValue).\(ext)"
                let targetURL = dirURL.appendingPathComponent(fileName)

                let writer = try await LockedFileWriter.createOffMain(
                    url: targetURL,
                    queue: stagingArea.ioQueue
                )
                let baseFraction = Double(index) * componentWeight

                let resourcePolicy: MediaNetworkPolicy =
                    entry.allowsNetwork
                    ? .allowNetwork(onProgress: { [weak self] fraction in
                        let overall = min(
                            1.0,
                            max(0.0, baseFraction + fraction * componentWeight)
                        )
                        Task {
                            await self?.broadcastProgress(entry: entry, fraction: overall)
                        }
                    })
                    : .localOnly

                let bytesWritten: Int64
                do {
                    bytesWritten = try await ResourceAcquisition.streamSingleResource(
                        resource: resource,
                        networkPolicy: resourcePolicy,
                        externalCancel: entry.streamCancel,
                        onChunk: { [stagingArea] chunk in
                            let delta = Int64(chunk.count)
                            if headroomTracker.shouldCheckHeadroom(
                                adding: delta,
                                interval: StagingArea.headroomCheckIntervalBytes
                            ) {
                                try stagingArea.verifyDiskHeadroomSync(additionalBytes: delta)
                            }
                            try writer.write(chunk)
                        }
                    )
                    try await writer.closeOffMain(queue: stagingArea.ioQueue)
                } catch {
                    await writer.closeQuietlyOffMain(queue: stagingArea.ioQueue)
                    throw error
                }

                guard bytesWritten > 0 else {
                    throw DeviceMediaError.emptyResource
                }
                try await stagingArea.finalizeReadOnlyFile(targetURL)
                leasedFiles.append(
                    LeasedResourceFile(
                        kind: kind,
                        originalFilename: resource.originalFilename,
                        uniformTypeIdentifier: resource.uniformTypeIdentifier,
                        fileURL: targetURL,
                        byteCount: bytesWritten
                    )
                )
            }

            let liveState = permissions.currentState()
            guard liveState.permissions.canRead else {
                throw DeviceMediaError.permissionDenied(
                    readAccess: liveState.permissions.readAccess
                )
            }
            guard !entry.isRetired, scopeEpochs[key.scope, default: 0] == entry.scopeEpoch else {
                throw DeviceMediaError.scopeRetired
            }

            guard let observedAfter = try await fetchLiveFilteredSnapshot(key: key) else {
                throw DeviceMediaError.notVisible(localIdentifier: key.localIdentifier)
            }
            guard observedAfter.revisionStamp == selection.snapshot.revisionStamp else {
                throw DeviceMediaError.assetModifiedDuringRead(localIdentifier: key.localIdentifier)
            }

            let postFetchState = permissions.currentState()
            guard postFetchState.permissions.canRead else {
                throw DeviceMediaError.permissionDenied(
                    readAccess: postFetchState.permissions.readAccess
                )
            }
            guard !entry.isRetired, scopeEpochs[key.scope, default: 0] == entry.scopeEpoch else {
                throw DeviceMediaError.scopeRetired
            }

            publishCompleted(
                entry: entry,
                selection: selection,
                directoryURL: dirURL,
                files: leasedFiles,
                diagnostics: diagnostics,
                elapsedMillis: Int64(Date().timeIntervalSince(startTime) * 1000)
            )
        } catch {
            if let allocatedDir {
                stagingArea.removeExportDirectory(directoryURL: allocatedDir)
            }
            let mapped = DeviceMediaError.map(error)
            diagnostics?(
                ExportDiagnosticEvent(
                    operationId: entry.exportId,
                    workload: slotWorkload,
                    stage: "export",
                    resourceKind: selection.resources.first.map {
                        AssetResourceKind(photoKitType: $0.type)
                    },
                    attempt: 1,
                    outcome: "failed",
                    errorDomain: mapped.errorDomainForDiagnostics,
                    errorCode: mapped.errorCodeForDiagnostics,
                    elapsedMillis: Int64(Date().timeIntervalSince(startTime) * 1000)
                )
            )
            failInFlight(entry: entry, error: mapped)
        }
    }

    private func fetchLiveFilteredSnapshot(key: ExportKey) async throws -> DeviceAsset? {
        try await runCancellableOffMain(on: lookupQueue) { cancel in
            try cancel.throwIfCancelled()
            return ResourceAcquisition.fetchFilteredPHAssetSync(
                localIdentifier: key.localIdentifier,
                includeHiddenAssets: key.includeHiddenAssets,
                includeCloudSharedAssets: key.includeCloudSharedAssets
            ).map(DeviceAsset.init(asset:))
        }
    }

    private func broadcastProgress(entry: InFlightExportEntry, fraction: Double) {
        for waiter in entry.waiters.values {
            waiter.onProgress?(fraction)
        }
    }

    private func publishCompleted(
        entry: InFlightExportEntry,
        selection: ResolvedResourceSelection,
        directoryURL: URL,
        files: [LeasedResourceFile],
        diagnostics: (@Sendable (ExportDiagnosticEvent) -> Void)?,
        elapsedMillis: Int64
    ) {
        removeInFlightEntry(entry)

        guard !entry.waiters.isEmpty,
            !entry.isRetired,
            scopeEpochs[entry.key.scope, default: 0] == entry.scopeEpoch
        else {
            stagingArea.removeExportDirectory(directoryURL: directoryURL)
            for waiter in entry.waiters.values {
                waiter.continuation.resume(throwing: DeviceMediaError.scopeRetired)
            }
            entry.waiters.removeAll()
            return
        }

        var record = CompletedExportRecord(
            exportId: entry.exportId,
            key: entry.key,
            asset: selection.snapshot,
            assetOriginalFilename: selection.assetOriginalFilename,
            resolvedRendition: selection.resolvedRendition,
            directoryURL: directoryURL,
            files: files,
            activeLeaseIds: [],
            isRetired: false
        )

        var deliveredCount = 0
        for waiter in entry.waiters.values {
            let lease = makeLeaseHandle(for: &record)
            deliveredCount += 1
            waiter.continuation.resume(returning: lease)
        }
        entry.waiters.removeAll()

        if deliveredCount == 0 {
            stagingArea.removeExportDirectory(directoryURL: directoryURL)
        } else {
            completedByKey[entry.key] = record
            completedById[record.exportId] = record
            diagnostics?(
                ExportDiagnosticEvent(
                    operationId: entry.exportId,
                    workload: entry.highestWorkload,
                    stage: "export",
                    resourceKind: files.first?.kind,
                    attempt: 1,
                    outcome: "succeeded",
                    elapsedMillis: elapsedMillis
                )
            )
        }
    }

    private func failInFlight(entry: InFlightExportEntry, error: DeviceMediaError) {
        removeInFlightEntry(entry)
        let waiters = Array(entry.waiters.values)
        entry.waiters.removeAll()
        for waiter in waiters {
            waiter.continuation.resume(throwing: error)
        }
    }

    private func expireWaiters(
        where predicate: (InFlightExportEntry, InFlightWaiter) -> Bool,
        error: DeviceMediaError
    ) {
        let allEntries = Array(inFlightLocal.values) + Array(inFlightNetwork.values)
        for entry in allEntries {
            var expiredWaiters: [InFlightWaiter] = []
            for (waiterId, waiter) in entry.waiters where predicate(entry, waiter) {
                expiredWaiters.append(waiter)
                entry.waiters.removeValue(forKey: waiterId)
            }
            guard !expiredWaiters.isEmpty else { continue }
            for waiter in expiredWaiters {
                waiter.continuation.resume(throwing: error)
            }
            if entry.waiters.isEmpty {
                entry.isRetired = true
                entry.gatePromotion.cancel(reason: error)
                entry.streamCancel.cancel(reason: error)
                entry.driverTask?.cancel()
                removeInFlightEntry(entry)
            }
        }
    }

    private func removeInFlightEntry(_ entry: InFlightExportEntry) {
        if entry.allowsNetwork {
            if inFlightNetwork[entry.key]?.exportId == entry.exportId {
                inFlightNetwork.removeValue(forKey: entry.key)
            }
        } else {
            if inFlightLocal[entry.key]?.exportId == entry.exportId {
                inFlightLocal.removeValue(forKey: entry.key)
            }
        }
    }

    private func makeLeaseHandle(for record: inout CompletedExportRecord) -> AssetLease {
        let leaseId = UUID()
        record.activeLeaseIds.insert(leaseId)
        return AssetLease(
            leaseId: leaseId,
            exportId: record.exportId,
            scope: record.key.scope,
            asset: record.asset,
            assetOriginalFilename: record.assetOriginalFilename,
            resolvedRendition: record.resolvedRendition,
            directoryURL: record.directoryURL,
            files: record.files,
            onRelease: { [weak self] exportId, releasedLeaseId in
                Task {
                    await self?.releaseLease(exportId: exportId, leaseId: releasedLeaseId)
                }
            }
        )
    }

    private func releaseLease(exportId: UUID, leaseId: UUID) {
        guard var record = completedById[exportId] else { return }
        record.activeLeaseIds.remove(leaseId)
        if record.activeLeaseIds.isEmpty {
            completedById.removeValue(forKey: exportId)
            if completedByKey[record.key]?.exportId == exportId {
                completedByKey.removeValue(forKey: record.key)
            }
            stagingArea.removeExportDirectory(directoryURL: record.directoryURL)
        } else {
            completedById[exportId] = record
            if !record.isRetired && completedByKey[record.key]?.exportId == exportId {
                completedByKey[record.key] = record
            }
        }
    }

    private func gateFor(_ workload: MediaWorkload) -> AsyncConcurrencyGate {
        switch workload {
        case .interactive: return interactiveGate
        case .backgroundUpload: return backgroundGate
        case .onDeviceAI: return aiGate
        }
    }
}

private final class LockedByteAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var bytesSinceCheck: Int64 = 0

    func shouldCheckHeadroom(adding delta: Int64, interval: Int64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        bytesSinceCheck += max(0, delta)
        if bytesSinceCheck >= interval {
            bytesSinceCheck = 0
            return true
        }
        return false
    }
}

private final class LockedFileWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?

    private init(handle: FileHandle) {
        self.handle = handle
    }

    static func createOffMain(url: URL, queue: DispatchQueue) async throws -> LockedFileWriter {
        try await runCancellableOffMain(on: queue) { cancel in
            try cancel.throwIfCancelled()
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            return LockedFileWriter(handle: handle)
        }
    }

    func write(_ data: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw DeviceMediaError.cancelled
        }
        try handle.write(contentsOf: data)
    }

    private func takeHandle() -> FileHandle? {
        lock.lock()
        defer { lock.unlock() }
        let current = handle
        handle = nil
        return current
    }

    func closeOffMain(queue: DispatchQueue) async throws {
        guard let current = takeHandle() else { return }
        let wrapped = SendableFileHandle(current)
        try await runCancellableOffMain(on: queue) { _ in
            try wrapped.handle.close()
        }
    }

    func closeQuietlyOffMain(queue: DispatchQueue) async {
        guard let current = takeHandle() else { return }
        let wrapped = SendableFileHandle(current)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                try? wrapped.handle.close()
                continuation.resume()
            }
        }
    }
}

private final class SendableFileHandle: @unchecked Sendable {
    let handle: FileHandle

    init(_ handle: FileHandle) {
        self.handle = handle
    }
}

/// PhotoKit may skip completion on cancel. Resume once after any active onChunk drains.
private final class RequestDataState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int64, Error>?
    private var requestId: PHAssetResourceDataRequestID?
    private var cancelReason: DeviceMediaError?
    private var chunkError: DeviceMediaError?
    private var osCompleted = false
    private var osCompletionError: DeviceMediaError?
    private var bytesReceived: Int64 = 0
    private var activeHandlerCount = 0
    private var completed = false

    func installContinuationOrFailIfCancelled(
        _ continuation: CheckedContinuation<Int64, Error>
    ) -> Bool {
        lock.lock()
        self.continuation = continuation
        let ready = takePendingCompletionLocked()
        lock.unlock()

        if let (pending, outcome) = ready {
            Self.resume(pending, with: outcome)
            return true
        }
        return false
    }

    func attachRequestId(_ id: PHAssetResourceDataRequestID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        requestId = id
        return !osCompleted && (cancelReason != nil || chunkError != nil)
    }

    func requestCancel(reason: DeviceMediaError) -> PHAssetResourceDataRequestID? {
        lock.lock()
        if cancelReason == nil {
            cancelReason = reason
        }
        let id = requestId
        let ready = takePendingCompletionLocked()
        lock.unlock()

        if let (pending, outcome) = ready {
            Self.resume(pending, with: outcome)
        }
        return id
    }

    func consumeChunk(
        _ chunk: Data,
        handler: @Sendable (Data) throws -> Void
    ) -> PHAssetResourceDataRequestID? {
        lock.lock()
        if completed || osCompleted || cancelReason != nil || chunkError != nil {
            let id = requestId
            lock.unlock()
            return id
        }
        activeHandlerCount += 1
        bytesReceived += Int64(chunk.count)
        lock.unlock()

        var caughtError: DeviceMediaError?
        do {
            try handler(chunk)
        } catch {
            caughtError = DeviceMediaError.map(error)
        }

        lock.lock()
        activeHandlerCount -= 1
        if let caughtError, chunkError == nil {
            chunkError = caughtError
        }
        let shouldCancelId = (cancelReason != nil || chunkError != nil) ? requestId : nil
        let ready = takePendingCompletionLocked()
        lock.unlock()

        if let (pending, outcome) = ready {
            Self.resume(pending, with: outcome)
        }
        return shouldCancelId
    }

    func completeFromOS(osError: Error?) {
        lock.lock()
        osCompleted = true
        if let osError, osCompletionError == nil {
            osCompletionError = DeviceMediaError.map(osError)
        }
        let ready = takePendingCompletionLocked()
        lock.unlock()

        if let (pending, outcome) = ready {
            Self.resume(pending, with: outcome)
        }
    }

    private func takePendingCompletionLocked() -> (
        CheckedContinuation<Int64, Error>, Result<Int64, DeviceMediaError>
    )? {
        guard !completed, activeHandlerCount == 0, let pending = continuation else {
            return nil
        }
        let outcome: Result<Int64, DeviceMediaError>
        if let cancelReason {
            outcome = .failure(cancelReason)
        } else if let chunkError {
            outcome = .failure(chunkError)
        } else if osCompleted {
            if let osCompletionError {
                outcome = .failure(osCompletionError)
            } else {
                outcome = .success(bytesReceived)
            }
        } else {
            return nil
        }
        completed = true
        continuation = nil
        return (pending, outcome)
    }

    private static func resume(
        _ continuation: CheckedContinuation<Int64, Error>,
        with outcome: Result<Int64, DeviceMediaError>
    ) {
        switch outcome {
        case .success(let bytes):
            continuation.resume(returning: bytes)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }
}
