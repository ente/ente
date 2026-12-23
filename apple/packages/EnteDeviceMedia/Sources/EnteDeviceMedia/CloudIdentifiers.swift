import Foundation
import Photos

public enum CloudIdentifierLookup: Sendable, Equatable {
    case resolved(String)
    case notFound
    case ambiguous
    case failed(DeviceMediaError)
}

public enum LocalIdentifierLookup: Sendable, Equatable {
    case resolved(String)
    case notFound
    case ambiguous(matchingLocalIdentifiers: [String])
    case failed(DeviceMediaError)
}

public final class CloudIdentifierResolver: @unchecked Sendable {
    public static let defaultBatchSize = 500

    private let photoLibrary: PHPhotoLibrary
    private let permissions: MediaPermissionManager
    private let workQueue = DispatchQueue(
        label: "io.ente.devicemedia.cloud-identifiers",
        qos: .utility
    )

    public init(
        photoLibrary: PHPhotoLibrary = .shared(),
        permissions: MediaPermissionManager = MediaPermissionManager()
    ) {
        self.photoLibrary = photoLibrary
        self.permissions = permissions
    }

    public func resolveCloudIdentifiers(
        forLocalIdentifiers localIdentifiers: [String],
        batchSize: Int = CloudIdentifierResolver.defaultBatchSize
    ) async throws -> [String: CloudIdentifierLookup] {
        let unique = Array(Set(localIdentifiers))
        guard !unique.isEmpty else { return [:] }
        let revision = try permissions.requireReadAccess()
        let chunkSize = max(1, batchSize)

        var output: [String: CloudIdentifierLookup] = [:]
        output.reserveCapacity(unique.count)

        for start in stride(from: 0, to: unique.count, by: chunkSize) {
            try Task.checkCancellation()
            let end = min(start + chunkSize, unique.count)
            let chunk = Array(unique[start..<end])
            let chunkResult: [String: CloudIdentifierLookup] = try await runCancellableOffMain(
                on: workQueue
            ) { cancel in
                try cancel.throwIfCancelled()
                try self.permissions.requireReadAccess(revision: revision)
                let mappings = self.photoLibrary.cloudIdentifierMappings(forLocalIdentifiers: chunk)
                var mapped: [String: CloudIdentifierLookup] = [:]
                mapped.reserveCapacity(chunk.count)
                for localId in chunk {
                    guard let result = mappings[localId] else {
                        mapped[localId] = .notFound
                        continue
                    }
                    switch result {
                    case .success(let cloudIdentifier):
                        mapped[localId] = .resolved(cloudIdentifier.stringValue)
                    case .failure(let error):
                        mapped[localId] = Self.mapCloudFailure(error)
                    }
                }
                return mapped
            }
            for (key, value) in chunkResult {
                output[key] = value
            }
        }
        try permissions.requireReadAccess(revision: revision)
        return output
    }

    public func resolveLocalIdentifiers(
        forCloudIdentifiers cloudIdentifiers: [String],
        batchSize: Int = CloudIdentifierResolver.defaultBatchSize
    ) async throws -> [String: LocalIdentifierLookup] {
        let unique = Array(Set(cloudIdentifiers))
        guard !unique.isEmpty else { return [:] }
        let revision = try permissions.requireReadAccess()
        let chunkSize = max(1, batchSize)

        var output: [String: LocalIdentifierLookup] = [:]
        output.reserveCapacity(unique.count)

        for start in stride(from: 0, to: unique.count, by: chunkSize) {
            try Task.checkCancellation()
            let end = min(start + chunkSize, unique.count)
            let chunk = Array(unique[start..<end])
            let chunkResult: [String: LocalIdentifierLookup] = try await runCancellableOffMain(
                on: workQueue
            ) { cancel in
                try cancel.throwIfCancelled()
                try self.permissions.requireReadAccess(revision: revision)
                var mapped: [String: LocalIdentifierLookup] = [:]
                mapped.reserveCapacity(chunk.count)
                var valid: [(String, PHCloudIdentifier)] = []
                valid.reserveCapacity(chunk.count)
                for key in chunk {
                    if let identifier = Self.deserialize(key) {
                        valid.append((key, identifier))
                    } else {
                        mapped[key] = .failed(
                            .invalidInput(reason: "Invalid PhotoKit cloud identifier"))
                    }
                }
                guard !valid.isEmpty else { return mapped }
                let mappings = self.photoLibrary.localIdentifierMappings(for: valid.map(\.1))
                for (key, cloudObject) in valid {
                    guard let result = mappings[cloudObject] else {
                        mapped[key] = .notFound
                        continue
                    }
                    switch result {
                    case .success(let localIdentifier):
                        mapped[key] = .resolved(localIdentifier)
                    case .failure(let error):
                        mapped[key] = Self.mapLocalFailure(error)
                    }
                }
                return mapped
            }
            for (key, value) in chunkResult {
                output[key] = value
            }
        }
        try permissions.requireReadAccess(revision: revision)
        return output
    }

    private static func deserialize(_ value: String) -> PHCloudIdentifier? {
        // The legacy initializer can return nil despite its nonoptional signature.
        return PHCloudIdentifier(stringValue: value)
    }

    private static func mapCloudFailure(_ error: Error) -> CloudIdentifierLookup {
        let nsError = error as NSError
        if nsError.domain == PHPhotosErrorDomain {
            switch nsError.code {
            case PHPhotosError.identifierNotFound.rawValue:
                return .notFound
            case PHPhotosError.multipleIdentifiersFound.rawValue:
                return .ambiguous
            default:
                break
            }
        }
        return .failed(DeviceMediaError.map(error))
    }

    private static func mapLocalFailure(_ error: Error) -> LocalIdentifierLookup {
        let nsError = error as NSError
        if nsError.domain == PHPhotosErrorDomain {
            switch nsError.code {
            case PHPhotosError.identifierNotFound.rawValue:
                return .notFound
            case PHPhotosError.multipleIdentifiersFound.rawValue:
                let candidates = (nsError.userInfo[PHLocalIdentifiersErrorKey] as? [String]) ?? []
                return .ambiguous(matchingLocalIdentifiers: candidates)
            default:
                break
            }
        }
        return .failed(DeviceMediaError.map(error))
    }
}
