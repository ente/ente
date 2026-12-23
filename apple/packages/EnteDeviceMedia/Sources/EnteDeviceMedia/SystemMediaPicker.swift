import Foundation
import ObjectiveC
import PhotosUI
import UIKit
import UniformTypeIdentifiers

public enum SystemMediaPickerFilter: String, Sendable, Hashable {
    case images
    case videos
    case livePhotos
    case imagesAndVideos

    var phPickerFilter: PHPickerFilter {
        switch self {
        case .images: return .images
        case .videos: return .videos
        case .livePhotos: return .livePhotos
        case .imagesAndVideos: return .any(of: [.images, .videos])
        }
    }
}

public enum SystemMediaRepresentationMode: String, Sendable, Hashable {
    case current
    case compatible

    var phRepresentationMode: PHPickerConfiguration.AssetRepresentationMode {
        switch self {
        case .current: return .current
        case .compatible: return .compatible
        }
    }
}

public struct SystemMediaPickerOptions: Sendable, Hashable {
    public let filter: SystemMediaPickerFilter
    public let selectionLimit: Int
    public let preferredRepresentationMode: SystemMediaRepresentationMode
    public let orderedSelection: Bool

    public init(
        filter: SystemMediaPickerFilter = .imagesAndVideos,
        selectionLimit: Int = 1,
        preferredRepresentationMode: SystemMediaRepresentationMode = .current,
        orderedSelection: Bool = false
    ) {
        self.filter = filter
        self.selectionLimit = max(0, selectionLimit)
        self.preferredRepresentationMode = preferredRepresentationMode
        self.orderedSelection = orderedSelection
    }
}

public struct PickedMediaFile: Sendable, Hashable {
    public let fileURL: URL
    public let uniformTypeIdentifier: String
    public let suggestedFilename: String?
    public let byteCount: Int64

    public init(
        fileURL: URL,
        uniformTypeIdentifier: String,
        suggestedFilename: String?,
        byteCount: Int64
    ) {
        self.fileURL = fileURL
        self.uniformTypeIdentifier = uniformTypeIdentifier
        self.suggestedFilename = suggestedFilename
        self.byteCount = byteCount
    }
}

public final class PickedMediaItem: @unchecked Sendable {
    public let registeredTypeIdentifiers: [String]
    public let suggestedName: String?

    private let providerBox: UncheckedItemProvider

    init(itemProvider: NSItemProvider) {
        self.registeredTypeIdentifiers = itemProvider.registeredTypeIdentifiers
        self.suggestedName = itemProvider.suggestedName
        self.providerBox = UncheckedItemProvider(itemProvider)
    }

    public var hasImage: Bool {
        providerBox.provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
    }

    public var hasVideo: Bool {
        providerBox.provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
    }

    public var hasLivePhoto: Bool {
        providerBox.provider.hasItemConformingToTypeIdentifier(UTType.livePhoto.identifier)
    }

    public func withFileRepresentation<T: Sendable>(
        typeIdentifier: String? = nil,
        _ body: @escaping @Sendable (PickedMediaFile) async throws -> T
    ) async throws -> T {
        let resolvedType = try resolveTypeIdentifier(explicit: typeIdentifier)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ente-picker-\(UUID().uuidString)",
            isDirectory: true
        )
        let copied = try await loadAndCopy(
            typeIdentifier: resolvedType,
            intoTempDirectory: tempDir
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }
        return try await body(copied)
    }

    public func copyFileRepresentation(
        to destinationURL: URL,
        typeIdentifier: String? = nil
    ) async throws -> PickedMediaFile {
        let resolvedType = try resolveTypeIdentifier(explicit: typeIdentifier)
        return try await loadAndCopyAtomically(
            typeIdentifier: resolvedType,
            to: destinationURL
        )
    }

    private func resolveTypeIdentifier(explicit: String?) throws -> String {
        if let explicit {
            guard providerBox.provider.hasItemConformingToTypeIdentifier(explicit) else {
                throw DeviceMediaError.renditionUnavailable(rendition: explicit)
            }
            return explicit
        }
        if hasVideo {
            return UTType.movie.identifier
        }
        if hasImage {
            return UTType.image.identifier
        }
        if let first = registeredTypeIdentifiers.first {
            return first
        }
        throw DeviceMediaError.invalidInput(reason: "Picked item exposes no readable file type")
    }

    private func loadAndCopy(
        typeIdentifier: String,
        intoTempDirectory tempDir: URL
    ) async throws -> PickedMediaFile {
        let providerBox = self.providerBox
        let suggestedName = self.suggestedName
        let state = PickerLoadState()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<PickedMediaFile, Error>) in
                if state.installOrFailIfCancelled(continuation) {
                    return
                }
                let progress = providerBox.provider.loadFileRepresentation(
                    forTypeIdentifier: typeIdentifier
                ) { sourceURL, error in
                    if state.isFinishedOrCancelled {
                        return
                    }
                    if let error {
                        state.complete(with: .failure(DeviceMediaError.map(error)))
                        return
                    }
                    guard let sourceURL else {
                        state.complete(with: .failure(DeviceMediaError.emptyResource))
                        return
                    }
                    do {
                        let fm = FileManager.default
                        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                        let filename = Self.safeFilename(
                            suggestedName: suggestedName,
                            sourceURL: sourceURL,
                            typeIdentifier: typeIdentifier
                        )
                        let destURL = tempDir.appendingPathComponent(filename)
                        // Copy synchronously because the OS deletes sourceURL on return.
                        try fm.copyItem(at: sourceURL, to: destURL)
                        let attrs = try fm.attributesOfItem(atPath: destURL.path)
                        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                        guard size > 0 else {
                            try? fm.removeItem(at: tempDir)
                            state.complete(with: .failure(DeviceMediaError.emptyResource))
                            return
                        }
                        try? fm.setAttributes(
                            [
                                .protectionKey: FileProtectionType
                                    .completeUntilFirstUserAuthentication,
                                .posixPermissions: NSNumber(value: 0o444),
                            ],
                            ofItemAtPath: destURL.path
                        )
                        let picked = PickedMediaFile(
                            fileURL: destURL,
                            uniformTypeIdentifier: typeIdentifier,
                            suggestedFilename: suggestedName ?? sourceURL.lastPathComponent,
                            byteCount: size
                        )
                        if !state.complete(with: .success(picked)) {
                            try? fm.removeItem(at: tempDir)
                        }
                    } catch {
                        try? FileManager.default.removeItem(at: tempDir)
                        state.complete(with: .failure(DeviceMediaError.map(error)))
                    }
                }
                if state.attachProgress(progress) {
                    progress.cancel()
                }
            }
        } onCancel: {
            if let progress = state.cancel() {
                progress.cancel()
            }
        }
    }

    private func loadAndCopyAtomically(
        typeIdentifier: String,
        to destinationURL: URL
    ) async throws -> PickedMediaFile {
        let providerBox = self.providerBox
        let suggestedName = self.suggestedName
        let state = PickerLoadState()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<PickedMediaFile, Error>) in
                if state.installOrFailIfCancelled(continuation) {
                    return
                }
                let progress = providerBox.provider.loadFileRepresentation(
                    forTypeIdentifier: typeIdentifier
                ) { sourceURL, error in
                    if state.isFinishedOrCancelled {
                        return
                    }
                    if let error {
                        state.complete(with: .failure(DeviceMediaError.map(error)))
                        return
                    }
                    guard let sourceURL else {
                        state.complete(with: .failure(DeviceMediaError.emptyResource))
                        return
                    }
                    let fm = FileManager.default
                    let parentDir = destinationURL.deletingLastPathComponent()
                    let partialURL = parentDir.appendingPathComponent(
                        ".partial-picker-\(UUID().uuidString)"
                    )
                    do {
                        if fm.fileExists(atPath: destinationURL.path) {
                            throw DeviceMediaError.invalidInput(
                                reason: "Destination file already exists"
                            )
                        }
                        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                        try fm.copyItem(at: sourceURL, to: partialURL)
                        let attrs = try fm.attributesOfItem(atPath: partialURL.path)
                        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                        guard size > 0 else {
                            try? fm.removeItem(at: partialURL)
                            state.complete(with: .failure(DeviceMediaError.emptyResource))
                            return
                        }
                        let picked = PickedMediaFile(
                            fileURL: destinationURL,
                            uniformTypeIdentifier: typeIdentifier,
                            suggestedFilename: suggestedName ?? sourceURL.lastPathComponent,
                            byteCount: size
                        )
                        if try !state.tryCommitDestination(
                            partialURL: partialURL,
                            destinationURL: destinationURL,
                            result: picked
                        ) {
                            try? fm.removeItem(at: partialURL)
                        }
                    } catch {
                        try? fm.removeItem(at: partialURL)
                        state.complete(with: .failure(DeviceMediaError.map(error)))
                    }
                }
                if state.attachProgress(progress) {
                    progress.cancel()
                }
            }
        } onCancel: {
            if let progress = state.cancel() {
                progress.cancel()
            }
        }
    }

    private static func safeFilename(
        suggestedName: String?,
        sourceURL: URL,
        typeIdentifier: String
    ) -> String {
        let extFromSource = StagingArea.boundedExtension(from: sourceURL.lastPathComponent)
        let extFromType =
            UTType(typeIdentifier)?.preferredFilenameExtension
            .map { StagingArea.boundedExtension(from: "f.\($0)") } ?? ""
        let ext = !extFromSource.isEmpty ? extFromSource : extFromType
        let baseRaw = (suggestedName ?? "picked").filter {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
        }
        let base = baseRaw.isEmpty ? "picked" : String(baseRaw.prefix(40))
        return ext.isEmpty ? base : "\(base).\(ext)"
    }
}

public enum SystemMediaPicker {
    private nonisolated(unsafe) static var coordinatorAssociationKey: UInt8 = 0
    @MainActor private static var activePresenters = Set<ObjectIdentifier>()

    @MainActor
    public static func makeViewController(
        options: SystemMediaPickerOptions = SystemMediaPickerOptions(),
        onComplete: @escaping @MainActor @Sendable ([PickedMediaItem]) -> Void
    ) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = options.filter.phPickerFilter
        configuration.selectionLimit = options.selectionLimit
        configuration.preferredAssetRepresentationMode =
            options.preferredRepresentationMode.phRepresentationMode
        configuration.selection = options.orderedSelection ? .ordered : .default

        let picker = PHPickerViewController(configuration: configuration)
        let coordinator = PickerCoordinator(onComplete: onComplete)
        picker.delegate = coordinator
        picker.presentationController?.delegate = coordinator
        objc_setAssociatedObject(
            picker,
            &coordinatorAssociationKey,
            coordinator,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
        return picker
    }

    @MainActor
    public static func present(
        from presenter: UIViewController,
        options: SystemMediaPickerOptions = SystemMediaPickerOptions()
    ) async throws -> [PickedMediaItem] {
        try Task.checkCancellation()
        guard presenter.viewIfLoaded?.window != nil else {
            throw DeviceMediaError.invalidInput(
                reason: "Presenter view controller is not attached to a window"
            )
        }
        guard !presenter.isBeingDismissed else {
            throw DeviceMediaError.invalidInput(
                reason: "Presenter view controller is being dismissed"
            )
        }
        let presenterId = ObjectIdentifier(presenter)
        guard presenter.presentedViewController == nil, !activePresenters.contains(presenterId)
        else {
            throw DeviceMediaError.invalidInput(
                reason: "Presenter view controller is already presenting another view controller"
            )
        }

        activePresenters.insert(presenterId)
        defer { activePresenters.remove(presenterId) }

        let state = PickerPresentationState()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<[PickedMediaItem], Error>) in
                if state.installOrFailIfCancelled(continuation) {
                    return
                }
                let picker = makeViewController(options: options) { items in
                    state.finish(with: .success(items))
                }
                state.attachPicker(picker)
                presenter.present(picker, animated: true)
            }
        } onCancel: {
            Task { @MainActor in
                state.cancelAndDismiss()
            }
        }
    }
}

private final class UncheckedItemProvider: @unchecked Sendable {
    let provider: NSItemProvider

    init(_ provider: NSItemProvider) {
        self.provider = provider
    }
}

private final class PickerCompletionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var onComplete: (@MainActor @Sendable ([PickedMediaItem]) -> Void)?

    init(onComplete: @escaping @MainActor @Sendable ([PickedMediaItem]) -> Void) {
        self.onComplete = onComplete
    }

    func takeCallback() -> (@MainActor @Sendable ([PickedMediaItem]) -> Void)? {
        lock.lock()
        let callback = onComplete
        onComplete = nil
        lock.unlock()
        return callback
    }
}

@MainActor
private final class PickerCoordinator: NSObject, PHPickerViewControllerDelegate,
    UIAdaptivePresentationControllerDelegate
{
    private let gate: PickerCompletionGate

    init(onComplete: @escaping @MainActor @Sendable ([PickedMediaItem]) -> Void) {
        self.gate = PickerCompletionGate(onComplete: onComplete)
    }

    deinit {
        if let callback = gate.takeCallback() {
            Task { @MainActor in
                callback([])
            }
        }
    }

    nonisolated func picker(
        _ picker: PHPickerViewController,
        didFinishPicking results: [PHPickerResult]
    ) {
        let items = results.map { PickedMediaItem(itemProvider: $0.itemProvider) }
        guard let callback = gate.takeCallback() else { return }
        Task { @MainActor in
            picker.dismiss(animated: true)
            callback(items)
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard let callback = gate.takeCallback() else { return }
        callback([])
    }
}

@MainActor
private final class PickerPresentationState {
    private var continuation: CheckedContinuation<[PickedMediaItem], Error>?
    private weak var picker: PHPickerViewController?
    private var cancelled = false
    private var completed = false

    func installOrFailIfCancelled(
        _ continuation: CheckedContinuation<[PickedMediaItem], Error>
    ) -> Bool {
        if cancelled {
            completed = true
            continuation.resume(throwing: DeviceMediaError.cancelled)
            return true
        }
        self.continuation = continuation
        return false
    }

    func attachPicker(_ picker: PHPickerViewController) {
        self.picker = picker
    }

    func finish(with result: Result<[PickedMediaItem], DeviceMediaError>) {
        guard !completed else { return }
        completed = true
        let pending = continuation
        continuation = nil
        switch result {
        case .success(let items):
            pending?.resume(returning: items)
        case .failure(let error):
            pending?.resume(throwing: error)
        }
    }

    func cancelAndDismiss() {
        cancelled = true
        picker?.dismiss(animated: true)
        finish(with: .failure(.cancelled))
    }
}

private final class PickerLoadState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<PickedMediaFile, Error>?
    private var progress: Progress?
    private var cancelled = false
    private var completed = false

    var isFinishedOrCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return completed || cancelled
    }

    func installOrFailIfCancelled(
        _ continuation: CheckedContinuation<PickedMediaFile, Error>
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

    func attachProgress(_ progress: Progress) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        self.progress = progress
        return cancelled
    }

    @discardableResult
    func complete(with result: Result<PickedMediaFile, DeviceMediaError>) -> Bool {
        lock.lock()
        guard !completed else {
            lock.unlock()
            return false
        }
        completed = true
        let pending = continuation
        continuation = nil
        lock.unlock()

        switch result {
        case .success(let value):
            pending?.resume(returning: value)
        case .failure(let error):
            pending?.resume(throwing: error)
        }
        return true
    }

    func tryCommitDestination(
        partialURL: URL,
        destinationURL: URL,
        result: PickedMediaFile
    ) throws -> Bool {
        lock.lock()
        guard !completed, !cancelled else {
            lock.unlock()
            return false
        }
        do {
            try FileManager.default.moveItem(at: partialURL, to: destinationURL)
        } catch {
            lock.unlock()
            throw error
        }
        completed = true
        let pending = continuation
        continuation = nil
        lock.unlock()

        pending?.resume(returning: result)
        return true
    }

    func cancel() -> Progress? {
        lock.lock()
        cancelled = true
        let currentProgress = progress
        let pending: CheckedContinuation<PickedMediaFile, Error>?
        if !completed {
            completed = true
            pending = continuation
            continuation = nil
        } else {
            pending = nil
        }
        lock.unlock()

        pending?.resume(throwing: DeviceMediaError.cancelled)
        return currentProgress
    }
}
