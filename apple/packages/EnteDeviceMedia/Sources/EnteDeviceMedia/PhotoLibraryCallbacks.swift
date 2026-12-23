import Photos

// Mixed Swift 5/6 builds can link incompatible compiler-generated async callbacks.
extension PHPhotoLibrary {
    static func requestAccess(for level: PHAccessLevel) async -> PHAuthorizationStatus {
        await withCheckedContinuation { continuation in
            requestAuthorization(for: level) { status in
                continuation.resume(returning: status)
            }
        }
    }

    func commitChanges(_ changes: @escaping () -> Void) async throws {
        if Task.isCancelled { throw DeviceMediaError.cancelled }
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, Error>) in
            performChanges(changes) { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: error ?? PHPhotosError(.internalError))
                }
            }
        }
    }
}
