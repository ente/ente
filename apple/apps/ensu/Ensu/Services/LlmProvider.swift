import Foundation
import os

func automaticMaxOutputTokens(contextLength: Int) -> Int {
    min(2048, max(1, contextLength / 4))
}

struct LlmModelSelection: Equatable {
    let id: String
    let contextLength: Int?

    private var isSmallModel: Bool { id == "lfm-350m" }
    var batchSize: Int { isSmallModel ? 128 : 512 }
    var contextCandidates: [Int] {
        let defaultContext = isSmallModel ? 2048 : 12000
        let requested = contextLength.flatMap { $0 > 0 ? $0 : nil } ?? defaultContext
        let desired = isSmallModel ? min(requested, defaultContext) : requested
        return ([desired] + [12000, 8192, 4096, 2048, 1024])
            .filter { $0 <= desired }
            .reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }
    }
}

struct DownloadProgress: Equatable {
    let percent: Int?
    let status: String
    var phase: DownloadPhase = .downloading
}

enum DownloadPhase {
    case downloading
    case loading
    case ready
}

extension Error {
    var isOutOfDiskSpace: Bool {
        var current: NSError? = self as NSError
        while let nsError = current {
            if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileWriteOutOfSpaceError {
                return true
            }
            if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(ENOSPC) {
                return true
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}

enum LlmMessageRole {
    case user
    case assistant
    case system

    var roleString: String {
        switch self {
        case .user:
            return "user"
        case .assistant:
            return "assistant"
        case .system:
            return "system"
        }
    }
}

struct LlmMessage {
    let text: String
    let role: LlmMessageRole
    let hasAttachments: Bool
}

struct GenerationSummary {
    let jobId: Int64
    let generatedTokens: Int
    let totalTimeMs: Int64?
}

struct RequiredModelValidationError: LocalizedError {
    let modelId: String

    var errorDescription: String? {
        "Downloaded model failed validation: \(modelId)"
    }
}

struct EmbeddingAssetInvalidError: LocalizedError {
    var errorDescription: String? { "Embedding model asset is invalid" }
}

struct ModelMemoryDeferred: Error {}
enum EmbeddingUse {
    case retrieval, automaticIndexing, manualIndexing
}

struct ModelMemoryUnavailable: LocalizedError {
    var errorDescription: String? { "Not enough free memory. Close other apps and try again." }
}

struct ModelImagesUnsupported: LocalizedError {
    var errorDescription: String? {
        "This model doesn't support images. Send a text-only message."
    }
}

private final class InferenceMemory: LlmExecutionMemory {
    func availableBytes() -> UInt64 { UInt64(os_proc_available_memory()) }
}

actor LlmProvider {
    private struct LoadedModelKey: Equatable {
        let id: String
        let requestedContextLength: Int?
    }

    private nonisolated let executionControl = LlmExecutionControl(memory: InferenceMemory())
    private nonisolated let responseResources = OSAllocatedUnfairLock(initialState: 0)
    private let assetStore: AssetStore
    private let transcriber: Transcriber
    private let knowledgeEmbedding: KnowledgeEmbeddingConfig
    private let embeddingAsset: Asset
    private var loadedModel: LlmModel?
    private var loadedContext: LlmContext?
    private var currentModelKey: LoadedModelKey?
    private var currentContextLength: Int?
    private var backendInitialized = false
    private var chatWarmupOwner: UUID?
    private var chatForeground = false
    private var appForeground = false
    private var memoryPressure = ModelMemoryPressureState()
    private var memoryPressureSuppressed: Bool {
        memoryPressure.suppressesOptionalWork(now: ProcessInfo.processInfo.systemUptime)
    }

    private func canAllocate(_ operation: LlmMemoryOperation, queryBytes: Int? = nil) -> Bool {
        let budget = llmMemoryBudget(
            surface: .ios, operation: operation, loadedChat: nil,
            queryBytes: queryBytes.map { UInt64(clamping: $0) })
        return UInt64(os_proc_available_memory()) >= budget.requiredBytes
    }

    private func hasRequiredWorkReserve() -> Bool {
        let headroom = UInt64(os_proc_available_memory())
        return llmHasRequiredWorkReserve(availableBytes: headroom)
    }

    func setChatForeground(_ active: Bool) async {
        chatForeground = active
        if !active { await releaseIdleResources() }
    }

    nonisolated func setInferenceForeground(_ active: Bool) {
        let foregroundThreads = max(1, ProcessInfo.processInfo.activeProcessorCount - 1)
        let threads = active ? foregroundThreads : min(4, foregroundThreads)
        try? executionControl.setParams(
            params: LlmExecutionParams(
                allowGpu: active, nThreads: Int32(threads),
                nThreadsGeneration: Int32(threads), batchSize: active ? 512 : 128))
    }

    nonisolated func retainResponseResources() -> ModelUseScope {
        responseResources.withLock { $0 += 1 }
        return ModelUseScope { [self] in
            responseResources.withLock { $0 -= 1 }
            Task { await releaseIdleResources() }
        }
    }

    func setAppForeground(_ active: Bool) async {
        appForeground = active
        if !active { await releaseIdleResources() }
    }

    func handleMemoryPressure() async {
        memoryPressure.recordPressure(now: ProcessInfo.processInfo.systemUptime)
        await releaseIdleResources()
    }

    private func releaseIdleResources() async {
        try? await modelLoadGate.withLock { reconcileIdleResources() }
    }

    private func reconcileIdleResources(recovering: Bool = false) {
        let force =
            recovering
            && (memoryPressure.suppressesOptionalWork(now: ProcessInfo.processInfo.systemUptime)
                || !canAllocate(.embedding, queryBytes: 0))
        guard
            force
                || memoryPressure.requiresCleanup(
                    appForeground: appForeground && chatForeground,
                    retainingResponse: responseResources.withLock { $0 > 0 },
                    now: ProcessInfo.processInfo.systemUptime
                )
        else { return }
        transcriber.unloadModel()
        unloadModel()
        memoryPressure.didCleanUp()
    }

    func runLiveVoice(
        stream: DictationStream, callback: any DictationStreamCallback
    ) async throws {
        do {
            try await withTaskCancellationHandler {
                try await withModelLock {
                    try Task.checkCancellation()
                    try prepareVoice()
                    let transcriber = transcriber
                    defer { transcriber.unloadModel() }
                    try await Task.detached(priority: .userInitiated) {
                        try stream.run(transcriber: transcriber, callback: callback)
                    }.value
                    try Task.checkCancellation()
                }
            } onCancel: {
                try? stream.abandon(reason: .interruption)
            }
        } catch {
            try? stream.abandon(reason: .failure)
            throw error
        }
    }

    private func prepareVoice() throws {
        loadedContext?.releaseMultimodal()
        if !canAllocate(.voice) {
            unloadModel()
            guard hasRequiredWorkReserve() else { throw ModelMemoryUnavailable() }
        }
    }

    private nonisolated let generationControl = OSAllocatedUnfairLock<ChatGenerationControl?>(
        initialState: nil)
    private let modelLoadGate = AsyncSerialGate()
    @MainActor weak var modelMaintenance: (any ModelMaintenance)?

    private func withModelLock<T>(
        isolation: isolated (any Actor)? = #isolation,
        suspendMaintenance: Bool = true,
        _ operation: () async throws -> T
    ) async throws -> T {
        var scope: ModelUseScope?
        defer { scope?.close() }
        if suspendMaintenance, let maintenance = await modelMaintenance {
            scope = await maintenance.suspendMaintenance()
            await maintenance.awaitMaintenance()
        }
        var recovering = false
        return try await modelLoadGate.withLock(
            onEnter: {
                await self.reconcileIdleResources()
                recovering = await self.memoryPressureSuppressed
            },
            onExit: { await self.reconcileIdleResources(recovering: recovering) }, operation)
    }

    init(
        assetStore: AssetStore, transcriber: Transcriber,
        knowledgeEmbedding: KnowledgeEmbeddingConfig
    ) {
        self.assetStore = assetStore
        self.transcriber = transcriber
        self.knowledgeEmbedding = knowledgeEmbedding
        self.embeddingAsset = knowledgeEmbeddingModelAsset()
        setInferenceForeground(false)
    }

    nonisolated func isEmbeddingModelReady() -> Bool {
        assetStore.isDownloaded(embeddingAsset)
    }

    nonisolated func isChatModelReady(_ selection: LlmModelSelection) -> Bool {
        assetStore.isDownloaded(chatAsset(selection))
    }

    nonisolated func isModelDownloaded(_ selection: LlmModelSelection) -> Bool {
        isChatModelReady(selection) && (!isEnsuPacksEnabled || isEmbeddingModelReady())
    }

    func missingModelDownloadSize(_ selection: LlmModelSelection) async -> Int64? {
        var total: Int64 = 0
        let asset = chatAsset(selection)
        if !assetStore.isDownloaded(asset) {
            guard let chatSize = await assetStore.estimateDownloadSize(asset) else {
                return nil
            }
            total += chatSize
        }
        if isEnsuPacksEnabled && !isEmbeddingModelReady() {
            guard let embeddingSize = await assetStore.estimateDownloadSize(embeddingAsset) else {
                return nil
            }
            total += embeddingSize
        }
        return total > 0 ? total : nil
    }

    func ensureRequiredModelsReady(
        _ selection: LlmModelSelection,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws {
        let capability = currentChatDeviceCapability()
        if !capability.isChatSupported {
            throw UnsupportedDeviceMemoryError(capability: capability)
        }

        let asset = chatAsset(selection)
        let missingAssets: [Asset] = try await withModelLock {
            let embeddingReady = isEmbeddingModelReady()
            if isEnsuPacksEnabled && !embeddingReady {
                _ = assetStore.removeDownloaded(embeddingAsset)
            }

            return [
                assetStore.isDownloaded(asset) ? nil : asset,
                (!isEnsuPacksEnabled || embeddingReady) ? nil : embeddingAsset,
            ].compactMap { $0 }
        }

        if !missingAssets.isEmpty {
            try await downloadAssets(missingAssets, onProgress: onProgress)
        }

        try await withModelLock {
            guard !isEnsuPacksEnabled || isEmbeddingModelReady() else {
                _ = assetStore.removeDownloaded(embeddingAsset)
                throw RequiredModelValidationError(modelId: knowledgeEmbedding.targetId)
            }
            try await ensureModelReadyLocked(
                selection,
                onProgress: onProgress,
                allowRecovery: false,
                shouldDownload: false
            )
            guard assetStore.isDownloaded(asset) else {
                throw RequiredModelValidationError(modelId: selection.id)
            }
        }
    }

    func ensureChatModelAssetsReady(
        _ selection: LlmModelSelection,
        downloadContext: AssetDownloadContext = .independent,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws {
        let capability = currentChatDeviceCapability()
        guard capability.isChatSupported else {
            throw UnsupportedDeviceMemoryError(capability: capability)
        }
        try await downloadAssets(
            [chatAsset(selection)], downloadContext: downloadContext, onProgress: onProgress)
        assetStore.cleanupObsoleteChatModels(selection.id)
    }

    func ensureModelReady(
        _ selection: LlmModelSelection,
        downloadContext: AssetDownloadContext = .independent,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws {
        try await withModelLock {
            try await ensureModelReadyLocked(
                selection, onProgress: onProgress, allowRecovery: true,
                downloadContext: downloadContext)
        }
    }

    func prewarmChatModelIfDownloaded(
        _ selection: LlmModelSelection, owner: UUID
    ) async throws -> ChatWarmupResult {
        let result: ChatWarmupResult = try await withModelLock {
            guard appForeground, chatForeground,
                isChatModelReady(selection)
            else { return .skipped }
            let cooldown = memoryPressure.remainingCooldown(
                now: ProcessInfo.processInfo.systemUptime)
            if cooldown > 0 { return .retryAfter(cooldown) }
            guard !memoryPressureSuppressed else { return .skipped }
            transcriber.unloadModel()
            try Task.checkCancellation()
            guard loadedContextLength(selection) == nil else {
                if chatWarmupOwner != nil { chatWarmupOwner = owner }
                return .ready
            }
            do {
                try await ensureModelReadyLocked(
                    selection, onProgress: { _ in }, allowRecovery: false, shouldDownload: false)
                try Task.checkCancellation()
                chatWarmupOwner = owner
            } catch {
                unloadModel()
                throw error
            }
            return .ready
        }
        guard case .ready = result else { return result }
        guard appForeground else { return .skipped }
        let cooldown = memoryPressure.remainingCooldown(now: ProcessInfo.processInfo.systemUptime)
        if cooldown > 0 { return .retryAfter(cooldown) }
        return !memoryPressureSuppressed && loadedContextLength(selection) != nil
            ? .ready : .skipped
    }

    func releaseChatWarmup(owner: UUID) async {
        try? await modelLoadGate.withLock {
            if chatWarmupOwner == owner { unloadModel() }
        }
    }

    private func ensureModelReadyLocked(
        _ selection: LlmModelSelection,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void,
        allowRecovery: Bool,
        shouldDownload: Bool = true,
        downloadContext: AssetDownloadContext = .independent
    ) async throws {
        chatWarmupOwner = nil
        let capability = currentChatDeviceCapability()
        if !capability.isChatSupported {
            throw UnsupportedDeviceMemoryError(capability: capability)
        }
        let modelKey = LoadedModelKey(
            id: selection.id, requestedContextLength: selection.contextLength)
        if currentModelKey == modelKey, loadedModel != nil, loadedContext != nil {
            return
        }

        transcriber.unloadModel()
        unloadModel()

        if !backendInitialized {
            try llmInitBackend()
            backendInitialized = true
        }

        let asset = chatAsset(selection)
        let wasAlreadyDownloaded = assetStore.isDownloaded(asset)
        if shouldDownload {
            try await downloadAssets(
                [asset], downloadContext: downloadContext, onProgress: onProgress)
        }

        assetStore.cleanupObsoleteChatModels(selection.id)

        onProgress(DownloadProgress(percent: 100, status: "Loading model...", phase: .loading))
        do {
            guard let modelPath = assetStore.llmModelPath(asset) else {
                throw RequiredModelValidationError(modelId: selection.id)
            }
            try loadModel(selection, modelPath: modelPath)
        } catch {
            if allowRecovery, wasAlreadyDownloaded, assetStore.removeDownloaded(asset) {
                onProgress(DownloadProgress(percent: 0, status: "Starting download..."))
                try await ensureModelReadyLocked(
                    selection, onProgress: onProgress, allowRecovery: false,
                    downloadContext: downloadContext)
                return
            }
            throw error
        }
        onProgress(DownloadProgress(percent: 100, status: "Ready", phase: .ready))
    }

    private func downloadAssets(
        _ assets: [Asset],
        downloadContext: AssetDownloadContext = .independent,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws {
        try await assetStore.download(assets: assets, context: downloadContext) {
            progress in
            onProgress(
                DownloadProgress(
                    percent: min(max(Int(progress.percentage), 0), 99),
                    status: progress.status
                )
            )
        }
    }

    func generateTitle(
        _ selection: LlmModelSelection,
        messages: [LlmMessage],
        onToken: @escaping @Sendable (String) -> Void
    ) async throws {
        let control = ChatGenerationControl()
        try await withTaskCancellationHandler {
            try await withModelLock {
                try control.checkCancellation()
                guard chatForeground, !memoryPressureSuppressed,
                    loadedContextLength(selection) != nil,
                    let model = loadedModel, let loadedContext
                else { throw ModelMemoryDeferred() }
                transcriber.unloadModel()
                loadedContext.releaseMultimodal()
                guard canAllocate(.title) else { throw ModelMemoryDeferred() }
                try control.checkCancellation()
                generationControl.withLock { $0 = control }
                defer { generationControl.withLock { $0 = nil } }
                let context = try model.newTitleContext(
                    chatContextSize: loadedContext.contextSize(),
                    nThreads: Int32(max(1, ProcessInfo.processInfo.activeProcessorCount - 1)),
                    nThreadsGeneration: nil
                )
                try context.setExecutionControl(control: executionControl)
                let outputTokens = 48
                let inputTokens = max(0, min(2000, Int(context.contextSize()) - outputTokens))
                let titleMessages = try context.truncateTextChatMessages(
                    messages: messages.map {
                        LlmChatMessage(role: $0.role.roleString, content: $0.text)
                    },
                    maxTokens: UInt32(inputTokens)
                )
                _ = try await generateChatLocked(
                    selection,
                    messages: titleMessages,
                    imageFiles: [], temperature: 0.2, maxTokens: outputTokens,
                    contextOverride: context, control: control, onToken: onToken
                )
            }
        } onCancel: {
            control.cancel(invalidatePreparation: false)
        }
    }

    func withConversationContext<T: Sendable>(
        _ selection: LlmModelSelection,
        downloadContext: AssetDownloadContext = .independent,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void = { _ in },
        _ operation: @MainActor (LlmContext, ChatGenerationControl) async throws -> T
    ) async throws -> T {
        let control = ChatGenerationControl()
        return try await withTaskCancellationHandler {
            try await withModelLock {
                try control.checkCancellation()
                generationControl.withLock { $0 = control }
                defer {
                    control.clearPreparationCancellation()
                    generationControl.withLock { $0 = nil }
                }
                try await ensureModelReadyLocked(
                    selection, onProgress: onProgress, allowRecovery: true,
                    downloadContext: downloadContext)
                try control.checkCancellation()
                guard let context = loadedContext else {
                    throw CancellationError()
                }
                transcriber.unloadModel()
                try control.checkCancellation()
                return try await operation(context, control)
            }
        } onCancel: {
            control.cancel(invalidatePreparation: false)
        }
    }

    func generateImageChat(
        _ selection: LlmModelSelection,
        messages: [LlmChatMessage],
        imageFiles: [URL],
        temperature: Float,
        maxTokens: UInt32,
        control: ChatGenerationControl,
        onPromptProgress: (@Sendable (Int32, Int32) -> Void)? = nil,
        onToken: @escaping @Sendable (String) -> Void
    ) async throws -> GenerationSummary {
        try await generateChatLocked(
            selection,
            messages: messages,
            imageFiles: imageFiles,
            temperature: temperature,
            maxTokens: Int(maxTokens),
            control: control,
            onPromptProgress: onPromptProgress,
            onToken: onToken
        )
    }

    func generateTurn(
        _ preparation: ConversationPreparation,
        temperature: Float,
        control: ChatGenerationControl,
        onPromptProgress: (@Sendable (Int32, Int32) -> Void)? = nil,
        onToken: @escaping @Sendable (String) -> Void
    ) async throws -> GenerationSummary {
        let sampling = chatSampling(temperature: temperature)
        let sink = CallbackSink { event in
            switch event {
            case let .promptProgress(_, processed, total):
                onPromptProgress?(processed, total)
            case let .text(_, text, _):
                onToken(text)
            case .done:
                break
            }
        }
        let summary = try await Task.detached {
            try control.checkCancellation()
            return try preparation.generate(sampling: sampling, callback: sink)
        }.value
        return GenerationSummary(
            jobId: summary.jobId,
            generatedTokens: Int(summary.generatedTokens ?? 0),
            totalTimeMs: summary.totalTimeMs
        )
    }

    private func chatSampling(temperature: Float) -> LlmSampling {
        LlmSampling(
            temperature: min(max(temperature, 0.35), 0.7),
            topP: 0.9,
            topK: 50,
            repeatPenalty: 1.18,
            frequencyPenalty: 0,
            presencePenalty: 0
        )
    }

    private func generateChatLocked(
        _ selection: LlmModelSelection,
        messages: [LlmChatMessage],
        imageFiles: [URL],
        temperature: Float,
        maxTokens: Int?,
        contextOverride: LlmContext? = nil,
        control: ChatGenerationControl,
        onPromptProgress: (@Sendable (Int32, Int32) -> Void)? = nil,
        onToken: @escaping @Sendable (String) -> Void
    ) async throws -> GenerationSummary {
        let capability = currentChatDeviceCapability()
        if !capability.isChatSupported {
            throw UnsupportedDeviceMemoryError(capability: capability)
        }
        guard let context = contextOverride ?? loadedContext else {
            throw NSError(
                domain: "LlmProvider", code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Model not loaded"])
        }
        defer { context.releaseMultimodal() }

        let asset = chatAsset(selection)
        let mmprojPath =
            imageFiles.isEmpty
            ? nil
            : assetStore.llmMmprojPath(asset)?.path
        if !imageFiles.isEmpty && mmprojPath == nil {
            throw ModelImagesUnsupported()
        }
        if mmprojPath != nil && !hasRequiredWorkReserve() {
            throw ModelMemoryUnavailable()
        }
        let sampling = chatSampling(temperature: temperature)

        let request = LlmChatRequest(
            messages: messages,
            templateOverride: nil,
            addAssistant: true,
            imagePaths: imageFiles.map { $0.path },
            mmprojPath: mmprojPath,
            mediaMarker: nil,
            maxTokens: maxTokens.map(Int32.init),
            temperature: sampling.temperature,
            topP: sampling.topP,
            topK: sampling.topK,
            repeatPenalty: sampling.repeatPenalty,
            frequencyPenalty: sampling.frequencyPenalty,
            presencePenalty: sampling.presencePenalty,
            seed: sampling.seed,
            stopSequences: nil,
            grammar: nil
        )

        let sink = CallbackSink { event in
            switch event {
            case let .promptProgress(_, processed, total):
                onPromptProgress?(processed, total)
            case let .text(jobId, text, _):
                control.setJob(jobId)
                onToken(text)
            case .done:
                break
            }
        }

        let summary = try await Task.detached {
            try control.checkCancellation()
            return try context.generateChatStream(request: request, callback: sink)
        }.value

        return GenerationSummary(
            jobId: summary.jobId,
            generatedTokens: Int(summary.generatedTokens ?? 0),
            totalTimeMs: summary.totalTimeMs
        )
    }

    func withRetrievalContext<T: Sendable>(
        queryBytes: Int,
        _ operation: @Sendable (_ embed: @Sendable (String) throws -> [Float]) async throws -> T
    ) async throws -> T {
        try await withEmbeddingContext(for: .retrieval, queryBytes: queryBytes) {
            context in
            try await operation { try context.embed(text: $0) }
        }
    }

    func withEmbeddingContext<T: Sendable>(
        for use: EmbeddingUse,
        queryBytes: Int = 0,
        checkCancellation: @Sendable () throws -> Void = {},
        _ operation: @Sendable (LlmContext) async throws -> T
    ) async throws -> T {
        try await withModelLock(suspendMaintenance: use == .retrieval) {
            try checkCancellation()
            let capability = currentChatDeviceCapability()
            if !capability.isChatSupported {
                throw UnsupportedDeviceMemoryError(capability: capability)
            }
            guard isEmbeddingModelReady() else {
                throw EmbeddingAssetInvalidError()
            }

            if use == .automaticIndexing && memoryPressureSuppressed {
                throw ModelMemoryDeferred()
            }
            transcriber.unloadModel()
            loadedContext?.releaseMultimodal()
            if !canAllocate(.embedding, queryBytes: use == .retrieval ? queryBytes : nil) {
                if use == .automaticIndexing && chatForeground && loadedModel != nil {
                    throw ModelMemoryDeferred()
                }
                unloadModel()
                guard hasRequiredWorkReserve() else {
                    if use == .automaticIndexing { throw ModelMemoryDeferred() }
                    throw ModelMemoryUnavailable()
                }
            }
            if !backendInitialized {
                try llmInitBackend()
                backendInitialized = true
            }

            guard let embeddingModelPath = assetStore.llmModelPath(embeddingAsset) else {
                throw EmbeddingAssetInvalidError()
            }
            var embeddingModel: LlmModel? = try LlmModel.load(
                params: LlmModelLoadParams(
                    modelPath: embeddingModelPath.path,
                    nGpuLayers: 0,
                    useMmap: true,
                    useMlock: false
                )
            )
            var embeddingContext: LlmContext?
            defer {
                embeddingContext = nil
                embeddingModel = nil
            }
            guard let model = embeddingModel else {
                throw EmbeddingAssetInvalidError()
            }
            let threadCount = max(1, ProcessInfo.processInfo.activeProcessorCount - 1)
            embeddingContext = try model.newEmbeddingContext(
                nThreads: Int32(threadCount)
            )
            guard let context = embeddingContext else {
                throw EmbeddingAssetInvalidError()
            }
            try context.setExecutionControl(control: executionControl)
            return try await operation(context)
        }
    }

    nonisolated func stopGeneration(invalidatePreparation: Bool = false) {
        if let control = generationControl.withLock({ $0 }) {
            control.cancel(invalidatePreparation: invalidatePreparation)
        } else {
            llmCancel(jobId: 0)
        }
    }

    func loadedContextLength(_ selection: LlmModelSelection) -> Int? {
        let modelKey = LoadedModelKey(
            id: selection.id, requestedContextLength: selection.contextLength)
        guard currentModelKey == modelKey, loadedModel != nil, loadedContext != nil else {
            return nil
        }
        return currentContextLength
    }

    private func unloadModel() {
        chatWarmupOwner = nil
        loadedContext = nil
        loadedModel = nil
        currentModelKey = nil
        currentContextLength = nil
    }

    private nonisolated func chatAsset(_ selection: LlmModelSelection) -> Asset {
        llmAsset(modelId: selection.id)
    }

    nonisolated func supportsImages(_ selection: LlmModelSelection) -> Bool {
        assetStore.llmMmprojPath(chatAsset(selection)) != nil
    }

    private func loadModel(_ selection: LlmModelSelection, modelPath: URL) throws {
        let params = LlmModelLoadParams(
            modelPath: modelPath.path, nGpuLayers: 0, useMmap: true, useMlock: false)
        let model = try LlmModel.load(params: params)
        loadedModel = model

        let candidates = selection.contextCandidates
        let threadCount = max(1, ProcessInfo.processInfo.activeProcessorCount - 1)

        for contextSize in candidates {
            do {
                let contextParams = LlmContextParams(
                    contextSize: Int32(contextSize), nThreads: Int32(threadCount),
                    nThreadsGeneration: nil,
                    nBatch: Int32(selection.batchSize))
                let context = try model.newContext(params: contextParams)
                try context.setExecutionControl(control: executionControl)
                loadedContext = context
                currentModelKey = LoadedModelKey(
                    id: selection.id, requestedContextLength: selection.contextLength)
                currentContextLength = Int(context.contextSize())
                return
            } catch {
                continue
            }
        }
        throw NSError(
            domain: "LlmProvider", code: -5,
            userInfo: [NSLocalizedDescriptionKey: "Failed to create context"])
    }
}

private final class CallbackSink: LlmGenerationEventCallback {
    private let handler: @Sendable (LlmGenerationEvent) -> Void

    init(handler: @escaping @Sendable (LlmGenerationEvent) -> Void) {
        self.handler = handler
    }

    func onEvent(event: LlmGenerationEvent) {
        handler(event)
    }
}

final class ChatGenerationControl: Sendable {
    private struct State {
        var cancelled = false
        var invalidated = false
        var cancelPreparation: (@Sendable () -> Void)?
        var stopTurn: (@Sendable () -> Void)?
        var preparing = true
        var jobId: Int64?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func checkCancellation() throws {
        if state.withLock({ $0.cancelled }) { throw CancellationError() }
    }

    func clearPreparationCancellation() {
        state.withLock {
            $0.cancelPreparation = nil
            $0.stopTurn = nil
        }
    }

    func setPreparationCancellation(_ cancel: @escaping @Sendable () -> Void) {
        let shouldCancel = state.withLock {
            $0.cancelPreparation = cancel
            return $0.cancelled
        }
        if shouldCancel { cancel() }
    }

    func beginAnswer() throws {
        try state.withLock {
            if $0.cancelled { throw CancellationError() }
            $0.preparing = false
        }
    }

    func setTurn(stop: @escaping @Sendable () -> Void) {
        let shouldStop = state.withLock {
            $0.stopTurn = stop
            return $0.cancelled && !$0.preparing && !$0.invalidated
        }
        if shouldStop { stop() }
    }

    func setJob(_ jobId: Int64) {
        let shouldCancel = state.withLock {
            $0.jobId = jobId
            return $0.cancelled
        }
        if shouldCancel { llmCancel(jobId: jobId) }
    }

    func cancel(invalidatePreparation: Bool) {
        let (cancelPreparation, stopTurn, jobId) = state.withLock {
            $0.cancelled = true
            $0.invalidated = $0.invalidated || invalidatePreparation
            let cancelPreparation = $0.preparing || $0.invalidated
            return (
                cancelPreparation ? $0.cancelPreparation : nil,
                cancelPreparation ? nil : $0.stopTurn,
                $0.jobId
            )
        }
        cancelPreparation?()
        stopTurn?()
        if let jobId { llmCancel(jobId: jobId) }
    }
}
