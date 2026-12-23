import Foundation

public struct StagingConfiguration: Sendable, Hashable {
    public let minFreeDiskHeadroomBytes: Int64

    public init(minFreeDiskHeadroomBytes: Int64 = 256 * 1024 * 1024) {
        self.minFreeDiskHeadroomBytes = max(0, minFreeDiskHeadroomBytes)
    }

    internal static func defaultRootURL() -> URL {
        let appSupport =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
        return
            appSupport
            .appendingPathComponent("EnteDeviceMedia", isDirectory: true)
            .appendingPathComponent("app", isDirectory: true)
    }
}

public struct LeasedResourceFile: Sendable, Hashable {
    public let kind: AssetResourceKind
    public let originalFilename: String
    public let uniformTypeIdentifier: String
    public let fileURL: URL
    public let byteCount: Int64

    public init(
        kind: AssetResourceKind,
        originalFilename: String,
        uniformTypeIdentifier: String,
        fileURL: URL,
        byteCount: Int64
    ) {
        self.kind = kind
        self.originalFilename = originalFilename
        self.uniformTypeIdentifier = uniformTypeIdentifier
        self.fileURL = fileURL
        self.byteCount = byteCount
    }
}

public enum ResolvedMediaRendition: String, Sendable, Codable, Hashable {
    case currentVisible
    case originalUnadjusted
    case originalFallbackForPartialEdit
    case legacyCompatLiveVideo
    case rawCompanion
}

public struct AcceptedImportRecord: Sendable, Codable, Hashable {
    public let importId: UUID
    public let scope: AccessScopeId
    public let fileURL: URL
    public let byteCount: Int64
    public let originalFilename: String?

    public init(
        importId: UUID,
        scope: AccessScopeId,
        fileURL: URL,
        byteCount: Int64,
        originalFilename: String?
    ) {
        self.importId = importId
        self.scope = scope
        self.fileURL = fileURL
        self.byteCount = byteCount
        self.originalFilename = originalFilename
    }
}

/// Keep alive until all reads finish, or use withExportLease so ARC cannot delete files early.
public final class AssetLease: @unchecked Sendable {
    public let leaseId: UUID
    public let exportId: UUID
    public let scope: AccessScopeId
    public let asset: DeviceAsset
    public let assetOriginalFilename: String?
    public let resolvedRendition: ResolvedMediaRendition
    public let directoryURL: URL
    public let files: [LeasedResourceFile]

    private let lock = NSLock()
    private var released = false
    private let onRelease: @Sendable (UUID, UUID) -> Void

    init(
        leaseId: UUID,
        exportId: UUID,
        scope: AccessScopeId,
        asset: DeviceAsset,
        assetOriginalFilename: String?,
        resolvedRendition: ResolvedMediaRendition,
        directoryURL: URL,
        files: [LeasedResourceFile],
        onRelease: @escaping @Sendable (UUID, UUID) -> Void
    ) {
        self.leaseId = leaseId
        self.exportId = exportId
        self.scope = scope
        self.asset = asset
        self.assetOriginalFilename = assetOriginalFilename
        self.resolvedRendition = resolvedRendition
        self.directoryURL = directoryURL
        self.files = files
        self.onRelease = onRelease
    }

    deinit {
        release()
    }

    public func release() {
        lock.lock()
        let alreadyReleased = released
        released = true
        lock.unlock()

        guard !alreadyReleased else { return }
        onRelease(exportId, leaseId)
    }
}

public final class StagingArea: @unchecked Sendable {
    private static let runPrefix = "run-"
    private static let runMarkerFilename = ".ente-staging-run"
    private static let importScopeFilename = ".ente-import-scope"
    private static let ownerLock = NSLock()
    private nonisolated(unsafe) static var processOwner: StagingArea?

    public let configuration: StagingConfiguration
    public var rootURL: URL {
        lock.lock()
        if let cached = cachedRootURL {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let resolved = StagingConfiguration.defaultRootURL()
        lock.lock()
        if let cached = cachedRootURL {
            lock.unlock()
            return cached
        }
        cachedRootURL = resolved
        lock.unlock()
        return resolved
    }
    public var leasesRootURL: URL {
        rootURL.appendingPathComponent("leases", isDirectory: true)
    }
    public var importsRootURL: URL {
        rootURL.appendingPathComponent("imports", isDirectory: true)
    }

    let ioQueue = DispatchQueue(label: "io.ente.devicemedia.staging.io", qos: .utility)
    private let lock = NSLock()
    private var cachedRootURL: URL?
    private let currentRunDirectoryName: String
    private var hasReclaimedPriorRuns = false

    public static func sharedOwner(
        configuration: StagingConfiguration = StagingConfiguration()
    ) -> StagingArea {
        ownerLock.lock()
        defer { ownerLock.unlock() }
        if let existing = processOwner {
            return existing
        }
        let created = StagingArea(configuration: configuration)
        processOwner = created
        return created
    }

    private init(configuration: StagingConfiguration) {
        self.configuration = configuration
        self.currentRunDirectoryName = "\(Self.runPrefix)\(UUID().uuidString)"
    }

    var currentRunDirectoryURL: URL {
        leasesRootURL.appendingPathComponent(currentRunDirectoryName, isDirectory: true)
    }

    @discardableResult
    public func reclaimPriorRunsOnce() async -> Int {
        do {
            return try await runCancellableOffMain(on: ioQueue) { _ in
                self.reclaimPriorRunsOnceSync()
            }
        } catch {
            return 0
        }
    }

    /// Caller must persist (importId, scope) first. Refuses to overwrite existing imports.
    public func acceptImport(
        importId: UUID,
        from sourceURL: URL,
        scope: AccessScopeId,
        originalFilename: String? = nil,
        expectedByteCount: Int64? = nil
    ) async throws -> AcceptedImportRecord {
        try await runCancellableOffMain(on: ioQueue) { cancel in
            try cancel.throwIfCancelled()
            let fm = FileManager.default
            guard fm.fileExists(atPath: sourceURL.path) else {
                throw DeviceMediaError.invalidInput(reason: "Import source does not exist")
            }
            let attrs = try fm.attributesOfItem(atPath: sourceURL.path)
            let sourceSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            guard sourceSize > 0 else {
                throw DeviceMediaError.emptyResource
            }
            if let expectedByteCount, expectedByteCount != sourceSize {
                throw DeviceMediaError.lengthMismatch(
                    expected: expectedByteCount,
                    actual: sourceSize
                )
            }

            try self.ensureProtectedDirectorySync(self.importsRootURL)
            try self.verifyDiskHeadroomSync(additionalBytes: sourceSize)

            let importDir = self.importsRootURL.appendingPathComponent(
                importId.uuidString,
                isDirectory: true
            )
            guard mkdir(importDir.path, 0o700) == 0 else {
                if errno == EEXIST {
                    throw DeviceMediaError.invalidInput(
                        reason: "Accepted import already exists for importId \(importId.uuidString)"
                    )
                }
                throw DeviceMediaError.osError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(errno),
                    message: "Could not create exclusive import directory"
                )
            }

            let ext = Self.boundedExtension(from: originalFilename ?? sourceURL.lastPathComponent)
            let finalName = ext.isEmpty ? "input" : "input.\(ext)"
            let scopeURL = importDir.appendingPathComponent(Self.importScopeFilename)
            let partialURL = importDir.appendingPathComponent(".partial-\(UUID().uuidString)")
            let destinationURL = importDir.appendingPathComponent(finalName)

            do {
                try self.applyDirectoryProtectionSync(importDir)
                guard let scopeData = scope.rawValue.data(using: .utf8) else {
                    throw DeviceMediaError.invalidInput(reason: "Invalid import scope identifier")
                }
                try scopeData.write(to: scopeURL, options: .atomic)

                let copied = try self.copyFileValidating(
                    from: sourceURL,
                    to: partialURL,
                    cancel: cancel
                )
                guard copied > 0 else {
                    throw DeviceMediaError.emptyResource
                }
                if let expectedByteCount, copied != expectedByteCount {
                    throw DeviceMediaError.lengthMismatch(
                        expected: expectedByteCount,
                        actual: copied
                    )
                }
                try self.applyFileProtectionAndReadOnlySync(partialURL)
                try fm.moveItem(at: partialURL, to: destinationURL)
                return AcceptedImportRecord(
                    importId: importId,
                    scope: scope,
                    fileURL: destinationURL,
                    byteCount: copied,
                    originalFilename: originalFilename
                )
            } catch {
                try? fm.removeItem(at: importDir)
                throw DeviceMediaError.map(error)
            }
        }
    }

    public func findAcceptedImport(
        importId: UUID,
        scope: AccessScopeId
    ) async -> AcceptedImportRecord? {
        do {
            return try await runCancellableOffMain(on: ioQueue) { cancel in
                try cancel.throwIfCancelled()
                let fm = FileManager.default
                let importDir = self.importsRootURL.appendingPathComponent(
                    importId.uuidString,
                    isDirectory: true
                )
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: importDir.path, isDirectory: &isDir), isDir.boolValue
                else {
                    return nil
                }
                guard self.readStoredImportScopeSync(in: importDir) == scope.rawValue else {
                    return nil
                }
                guard let finalized = self.findFinalizedImportFileSync(in: importDir) else {
                    return nil
                }
                return AcceptedImportRecord(
                    importId: importId,
                    scope: scope,
                    fileURL: finalized.url,
                    byteCount: finalized.byteCount,
                    originalFilename: nil
                )
            }
        } catch {
            return nil
        }
    }

    @discardableResult
    public func retireAcceptedImport(
        _ importId: UUID,
        expectedScope: AccessScopeId? = nil
    ) async -> Bool {
        do {
            return try await runCancellableOffMain(on: ioQueue) { _ in
                let fm = FileManager.default
                let importDir = self.importsRootURL.appendingPathComponent(
                    importId.uuidString,
                    isDirectory: true
                )
                guard fm.fileExists(atPath: importDir.path) else { return false }
                if let expectedScope {
                    let storedScope = self.readStoredImportScopeSync(in: importDir)
                    if let storedScope {
                        guard storedScope == expectedScope.rawValue else { return false }
                    } else if self.findFinalizedImportFileSync(in: importDir) != nil {
                        return false
                    }
                }
                try fm.removeItem(at: importDir)
                return true
            }
        } catch {
            return false
        }
    }

    static let headroomCheckIntervalBytes: Int64 = 4 * 1024 * 1024

    func allocateExportDirectory(exportId: UUID) async throws -> URL {
        try await runCancellableOffMain(on: ioQueue) { cancel in
            try cancel.throwIfCancelled()
            _ = self.reclaimPriorRunsOnceSync()
            try self.ensureProtectedDirectorySync(self.leasesRootURL)
            try self.ensureOwnedRunDirectorySync()
            try self.verifyDiskHeadroomSync(additionalBytes: 0)

            let dirURL = self.currentRunDirectoryURL.appendingPathComponent(
                exportId.uuidString,
                isDirectory: true
            )
            do {
                try FileManager.default.createDirectory(
                    at: dirURL,
                    withIntermediateDirectories: true
                )
                try self.applyDirectoryProtectionSync(dirURL)
                return dirURL
            } catch {
                throw DeviceMediaError.map(error)
            }
        }
    }

    func finalizeReadOnlyFile(_ fileURL: URL) async throws {
        try await runCancellableOffMain(on: ioQueue) { cancel in
            try cancel.throwIfCancelled()
            try self.applyFileProtectionAndReadOnlySync(fileURL)
        }
    }

    private func readStoredImportScopeSync(in importDir: URL) -> String? {
        let scopeURL = importDir.appendingPathComponent(Self.importScopeFilename)
        guard let data = try? Data(contentsOf: scopeURL) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func findFinalizedImportFileSync(in importDir: URL) -> (url: URL, byteCount: Int64)? {
        let fm = FileManager.default
        guard
            let entries = try? fm.contentsOfDirectory(
                at: importDir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: []
            )
        else {
            return nil
        }
        for entry in entries {
            let name = entry.lastPathComponent
            if name.hasPrefix(".") { continue }
            guard
                let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                values.isRegularFile == true,
                let size = values.fileSize,
                size > 0
            else {
                continue
            }
            return (entry, Int64(size))
        }
        return nil
    }

    func removeExportDirectory(directoryURL: URL) {
        ioQueue.async {
            try? FileManager.default.removeItem(at: directoryURL)
        }
    }

    private func ensureOwnedRunDirectorySync() throws {
        let runURL = currentRunDirectoryURL
        try ensureProtectedDirectorySync(runURL)
        let markerURL = runURL.appendingPathComponent(Self.runMarkerFilename)
        if !FileManager.default.fileExists(atPath: markerURL.path) {
            FileManager.default.createFile(atPath: markerURL.path, contents: Data())
        }
    }

    func verifyDiskHeadroomSync(additionalBytes: Int64) throws {
        let probeURL =
            FileManager.default.fileExists(atPath: rootURL.path)
            ? rootURL
            : rootURL.deletingLastPathComponent()
        guard
            let values = try? probeURL.resourceValues(
                forKeys: [.volumeAvailableCapacityForImportantUsageKey]
            ),
            let available = values.volumeAvailableCapacityForImportantUsage
        else {
            return
        }
        let required = configuration.minFreeDiskHeadroomBytes + max(0, additionalBytes)
        if available < required {
            throw DeviceMediaError.storageFull
        }
    }

    private func reclaimPriorRunsOnceSync() -> Int {
        lock.lock()
        if hasReclaimedPriorRuns {
            lock.unlock()
            return 0
        }
        hasReclaimedPriorRuns = true
        let currentName = currentRunDirectoryName
        lock.unlock()

        let fm = FileManager.default
        let leasesURL = leasesRootURL
        if (try? rootURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
            || (try? leasesURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
        {
            return 0
        }
        guard
            let entries = try? fm.contentsOfDirectory(
                at: leasesURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            )
        else {
            return 0
        }

        var removed = 0
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink != true, values?.isDirectory == true else { continue }
            let name = entry.lastPathComponent
            guard name != currentName, Self.isOwnedRunDirectoryName(name) else { continue }
            let marker = entry.appendingPathComponent(Self.runMarkerFilename)
            let markerValues = try? marker.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
            )
            guard markerValues?.isSymbolicLink != true, markerValues?.isRegularFile == true else {
                continue
            }
            do {
                try fm.removeItem(at: entry)
                removed += 1
            } catch {
                continue
            }
        }
        return removed
    }

    static func isOwnedRunDirectoryName(_ name: String) -> Bool {
        guard name.hasPrefix(runPrefix) else { return false }
        let suffix = String(name.dropFirst(runPrefix.count))
        return UUID(uuidString: suffix) != nil
    }

    private func ensureProtectedDirectorySync(_ url: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try applyDirectoryProtectionSync(url)
    }

    private func applyDirectoryProtectionSync(_ url: URL) throws {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try mutableURL.setResourceValues(values)
            let verified = try mutableURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
            guard verified.isExcludedFromBackup == true else {
                throw DeviceMediaError.backupExclusionFailed(path: url.path)
            }
        } catch let error as DeviceMediaError {
            throw error
        } catch {
            throw DeviceMediaError.backupExclusionFailed(path: url.path)
        }
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
    }

    private func applyFileProtectionAndReadOnlySync(_ url: URL) throws {
        try FileManager.default.setAttributes(
            [
                .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
                .posixPermissions: NSNumber(value: 0o444),
            ],
            ofItemAtPath: url.path
        )
    }

    private func copyFileValidating(
        from sourceURL: URL,
        to destURL: URL,
        cancel: DispatchCancellationFlag
    ) throws -> Int64 {
        let reader = try FileHandle(forReadingFrom: sourceURL)
        defer { try? reader.close() }
        FileManager.default.createFile(atPath: destURL.path, contents: nil)
        let writer = try FileHandle(forWritingTo: destURL)
        defer { try? writer.close() }

        var total: Int64 = 0
        var sinceHeadroomCheck: Int64 = 0
        while true {
            try cancel.throwIfCancelled()
            let chunk = try reader.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty { break }
            sinceHeadroomCheck += Int64(chunk.count)
            if sinceHeadroomCheck >= Self.headroomCheckIntervalBytes {
                try verifyDiskHeadroomSync(additionalBytes: Int64(chunk.count))
                sinceHeadroomCheck = 0
            }
            try writer.write(contentsOf: chunk)
            total += Int64(chunk.count)
        }
        try writer.synchronize()
        return total
    }

    static func boundedExtension(from filename: String) -> String {
        let ext = URL(fileURLWithPath: filename).pathExtension
        let clean = ext.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return String(clean.prefix(16))
    }
}
