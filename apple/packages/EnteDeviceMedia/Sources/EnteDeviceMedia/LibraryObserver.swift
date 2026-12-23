import Foundation
import Photos

public struct LibraryChangeSignal: Sendable, Hashable {
    public let observedAt: Date
    public let readAccess: MediaReadAccess
    public let visibilityRevision: UInt64

    public init(observedAt: Date, readAccess: MediaReadAccess, visibilityRevision: UInt64) {
        self.observedAt = observedAt
        self.readAccess = readAccess
        self.visibilityRevision = visibilityRevision
    }
}

public final class LibraryChangeObserver: NSObject, PHPhotoLibraryChangeObserver,
    @unchecked Sendable
{
    private let registrationQueue = DispatchQueue(
        label: "io.ente.devicemedia.observer.registration",
        qos: .utility
    )
    private let lock = NSLock()
    private let photoLibrary: PHPhotoLibrary
    private let permissions: MediaPermissionManager
    private var continuations: [UUID: AsyncStream<LibraryChangeSignal>.Continuation] = [:]
    private var isRegistered = false

    public init(
        photoLibrary: PHPhotoLibrary = .shared(),
        permissions: MediaPermissionManager
    ) {
        self.photoLibrary = photoLibrary
        self.permissions = permissions
        super.init()
    }

    deinit {
        lock.lock()
        let active = Array(continuations.values)
        continuations.removeAll()
        let wasRegistered = isRegistered
        isRegistered = false
        lock.unlock()

        if wasRegistered {
            photoLibrary.unregisterChangeObserver(self)
        }
        for continuation in active {
            continuation.finish()
        }
    }

    public func changes() -> AsyncStream<LibraryChangeSignal> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            lock.lock()
            continuations[id] = continuation
            lock.unlock()

            reconcileRegistration()

            continuation.onTermination = { [weak self] _ in
                self?.removeSubscriber(id: id)
            }
        }
    }

    public func photoLibraryDidChange(_ changeInstance: PHChange) {
        // Ordinary inserts under unchanged .limited access must not advance visibilityRevision.
        let state = permissions.currentState()
        let signal = LibraryChangeSignal(
            observedAt: Date(),
            readAccess: state.permissions.readAccess,
            visibilityRevision: state.visibilityRevision
        )

        lock.lock()
        let activeContinuations = Array(continuations.values)
        lock.unlock()

        for continuation in activeContinuations {
            continuation.yield(signal)
        }
    }

    private func removeSubscriber(id: UUID) {
        lock.lock()
        continuations.removeValue(forKey: id)
        lock.unlock()
        reconcileRegistration()
    }

    private func reconcileRegistration() {
        registrationQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let wantsRegistration = !self.continuations.isEmpty
            let shouldRegister = wantsRegistration && !self.isRegistered
            let shouldUnregister = !wantsRegistration && self.isRegistered
            if shouldRegister {
                self.isRegistered = true
            } else if shouldUnregister {
                self.isRegistered = false
            }
            self.lock.unlock()

            if shouldRegister {
                self.photoLibrary.register(self)
            } else if shouldUnregister {
                self.photoLibrary.unregisterChangeObserver(self)
            }
        }
    }
}
