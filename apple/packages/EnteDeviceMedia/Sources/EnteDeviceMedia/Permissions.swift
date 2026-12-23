import Foundation
import Photos
import PhotosUI
import UIKit

public enum MediaReadAccess: String, Sendable, Codable, Hashable {
    case notDetermined
    case restricted
    case denied
    case limited
    case full

    public var canRead: Bool {
        self == .limited || self == .full
    }

    init(status: PHAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .restricted: self = .restricted
        case .denied: self = .denied
        case .limited: self = .limited
        case .authorized: self = .full
        @unknown default: self = .denied
        }
    }
}

public enum MediaWriteAccess: String, Sendable, Codable, Hashable {
    case notDetermined
    case restricted
    case denied
    case authorized

    public var canAdd: Bool {
        self == .authorized
    }

    init(status: PHAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .restricted: self = .restricted
        case .denied: self = .denied
        case .authorized, .limited: self = .authorized
        @unknown default: self = .denied
        }
    }
}

public struct MediaPermissions: Sendable, Codable, Hashable {
    public let readAccess: MediaReadAccess
    public let addOnlyAccess: MediaWriteAccess

    public var canRead: Bool { readAccess.canRead }
    public var canBrowseFullLibrary: Bool { readAccess == .full }
    public var canAdd: Bool { readAccess.canRead || addOnlyAccess.canAdd }

    public init(readAccess: MediaReadAccess, addOnlyAccess: MediaWriteAccess) {
        self.readAccess = readAccess
        self.addOnlyAccess = addOnlyAccess
    }
}

public struct AccessStateSnapshot: Sendable, Hashable {
    public let permissions: MediaPermissions
    public let visibilityRevision: UInt64

    public init(permissions: MediaPermissions, visibilityRevision: UInt64) {
        self.permissions = permissions
        self.visibilityRevision = visibilityRevision
    }
}

public final class MediaPermissionManager: @unchecked Sendable {
    private let lock = NSLock()
    private var revision: UInt64 = 1
    private var lastObservedReadAccess: MediaReadAccess
    private var listeners: [UUID: @Sendable (AccessStateSnapshot) -> Void] = [:]

    public init() {
        self.lastObservedReadAccess = MediaReadAccess(
            status: PHPhotoLibrary.authorizationStatus(for: .readWrite)
        )
    }

    public func currentState() -> AccessStateSnapshot {
        observeState(forceAdvanceOnLimited: false, forceAdvance: false)
    }

    @discardableResult
    func requireReadAccess(revision: UInt64? = nil) throws -> UInt64 {
        let state = currentState()
        let access = state.permissions.readAccess
        guard access.canRead else {
            throw DeviceMediaError.permissionDenied(readAccess: access)
        }
        if let revision, revision != state.visibilityRevision {
            throw DeviceMediaError.cancelled
        }
        return state.visibilityRevision
    }

    public func currentPermissions() -> MediaPermissions {
        currentState().permissions
    }

    public func currentVisibilityRevision() -> UInt64 {
        currentState().visibilityRevision
    }

    // Photos can silently remove items from a limited selection.
    @discardableResult
    public func refreshOnForegroundResume() -> AccessStateSnapshot {
        observeState(forceAdvanceOnLimited: true, forceAdvance: false)
    }

    @discardableResult
    public func markVisibilityChanged() -> AccessStateSnapshot {
        observeState(forceAdvanceOnLimited: false, forceAdvance: true)
    }

    private func observeState(
        forceAdvanceOnLimited: Bool,
        forceAdvance: Bool
    ) -> AccessStateSnapshot {
        lock.lock()
        let readAccess = MediaReadAccess(
            status: PHPhotoLibrary.authorizationStatus(for: .readWrite)
        )
        let addOnly = MediaWriteAccess(
            status: PHPhotoLibrary.authorizationStatus(for: .addOnly)
        )
        let perms = MediaPermissions(readAccess: readAccess, addOnlyAccess: addOnly)
        let shouldAdvance =
            forceAdvance
            || (readAccess != lastObservedReadAccess)
            || (forceAdvanceOnLimited && readAccess == .limited)
        lastObservedReadAccess = readAccess
        if shouldAdvance {
            revision &+= 1
        }
        let snapshot = AccessStateSnapshot(permissions: perms, visibilityRevision: revision)
        let callbacks = shouldAdvance ? Array(listeners.values) : []
        lock.unlock()

        for callback in callbacks {
            callback(snapshot)
        }
        return snapshot
    }

    func addVisibilityChangeListener(
        _ listener: @escaping @Sendable (AccessStateSnapshot) -> Void
    ) -> UUID {
        let id = UUID()
        lock.lock()
        listeners[id] = listener
        lock.unlock()
        return id
    }

    func removeVisibilityChangeListener(_ id: UUID) {
        lock.lock()
        listeners.removeValue(forKey: id)
        lock.unlock()
    }

    public func requestReadWritePermission() async -> MediaPermissions {
        _ = await PHPhotoLibrary.requestAccess(for: .readWrite)
        return markVisibilityChanged().permissions
    }

    public func requestAddOnlyPermission() async -> MediaPermissions {
        _ = await PHPhotoLibrary.requestAccess(for: .addOnly)
        return currentPermissions()
    }

    @MainActor
    public func presentLimitedLibraryPicker(from presenter: UIViewController) async -> [String] {
        guard currentPermissions().readAccess == .limited,
            presenter.viewIfLoaded?.window != nil, !presenter.isBeingDismissed,
            presenter.presentedViewController == nil
        else { return [] }

        let addedIds: [String] = await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: presenter) { added in
                continuation.resume(returning: added)
            }
        }
        // Apple's picker callback reports additions only, not deselections.
        _ = markVisibilityChanged()
        return addedIds
    }

    @available(iOSApplicationExtension, unavailable)
    @MainActor
    public func openAppSettings() async -> Bool {
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
            return false
        }
        return await withCheckedContinuation { continuation in
            UIApplication.shared.open(url) { success in
                continuation.resume(returning: success)
            }
        }
    }
}
