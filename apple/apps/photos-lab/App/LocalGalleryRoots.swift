import EnteLocalMediaUnstable
import Foundation

enum LocalStorageError: Error {
    case missingContainer
    case backupExclusionFailed
}

/// Manages fail-closed backup-excluded local storage roots inside the app's
/// private Application Support container (outside the App Group).
enum LocalGalleryRoots {
    static func ensureLocalDirectory(baseURL: URL? = nil) throws -> URL {
        let root: URL
        if let baseURL {
            root = baseURL
        } else {
            guard
                let appSupport = FileManager.default.urls(
                    for: .applicationSupportDirectory, in: .userDomainMask
                ).first
            else {
                throw LocalStorageError.missingContainer
            }
            root = appSupport
        }
        var localDir = root.appending(path: "local", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try localDir.setResourceValues(values)
        let verified = try localDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        guard verified.isExcludedFromBackup == true else {
            throw LocalStorageError.backupExclusionFailed
        }
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: localDir.path
        )
        return localDir
    }

    static func openLocalGalleryStore(baseURL: URL? = nil) throws -> RustLocalGalleryStore {
        installAbortPanicHook()
        let dir = try ensureLocalDirectory(baseURL: baseURL)
        let dbURL = dir.appending(path: "local_gallery.db")
        return try RustLocalGalleryStore.openOrReset(path: dbURL.path)
    }
}
