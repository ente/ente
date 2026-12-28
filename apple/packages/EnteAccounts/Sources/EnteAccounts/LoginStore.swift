import EnteKeychain
import Foundation
import Security

public actor LoginStore {
    public static let defaultServer = defaultApiOrigin()

    private let accounts: RustLoginStore

    public init(
        package: String, version: String, passkeyRedirect: String, keychain: Keychain,
        appGroup: String
    ) {
        accounts = RustLoginStore(
            package: package, version: version, passkeyRedirect: passkeyRedirect,
            storage: DeviceStorage(package: package, keychain: keychain, appGroup: appGroup))
    }

    public nonisolated var rustStore: RustLoginStore { accounts }

    public nonisolated func authFlow() -> RustAuthentication { accounts.authFlow() }

    public func snapshot() throws -> AccountSnapshot { try accounts.snapshot() }
    public func select(_ id: String) throws { try accounts.select(id: id) }
    public func devices(_ id: String) async throws -> [DeviceSession] {
        try await accounts.devices(id: id)
    }

    public func recoveryWords(_ id: String) throws -> String {
        try accounts.recoveryWords(id: id)
    }

    public func logout(_ id: String) throws -> Task<Void, Error>? {
        guard let revocation = try accounts.logout(id: id) else { return nil }
        return Task { try await revocation.revoke() }
    }
}

extension AccountReader {
    public convenience init(package: String, version: String, keychain: Keychain, appGroup: String)
    {
        self.init(
            package: package, version: version,
            storage: DeviceStorage(package: package, keychain: keychain, appGroup: appGroup))
    }
}

private final class DeviceStorage: AccountStorage {
    private let key: KeychainItem
    private let group: String
    private let protection: Data.WritingOptions

    init(package: String, keychain: Keychain, appGroup: String) {
        key = keychain.item(service: package + ".account", key: "installation")
        group = appGroup
        protection =
            switch keychain.access {
            case .afterFirstUnlock: .completeFileProtectionUntilFirstUserAuthentication
            case .whenUnlocked, .whenPasscodeSet: .completeFileProtection
            }
    }

    private func directory() throws -> URL {
        guard
            let root = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group)
        else { throw StorageError.Failed }
        return root.appending(path: "global", directoryHint: .isDirectory)
    }

    func readVault() throws -> Data? {
        try access {
            do {
                return try Data(contentsOf: directory().appending(path: "accounts.vault"))
            } catch CocoaError.fileReadNoSuchFile {
                return nil
            }
        }
    }

    func writeVault(bytes: Data) throws {
        try access {
            var directory = try directory()
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try directory.setResourceValues(attributes)
            directory.removeCachedResourceValue(forKey: .isExcludedFromBackupKey)
            guard
                try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
                    .isExcludedFromBackup == true
            else { throw StorageError.Failed }
            try bytes.write(
                to: directory.appending(path: "accounts.vault"), options: [.atomic, protection])
        }
    }

    func readKey() throws -> Data? {
        try access { try key.read() }
    }

    func writeKey(bytes: Data) throws {
        try access { try key.write(bytes) }
    }

    private func access<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch KeychainError.status(errSecInteractionNotAllowed) {
            throw StorageError.Locked
        } catch CocoaError.fileReadNoPermission, CocoaError.fileWriteNoPermission {
            throw StorageError.Locked
        } catch let failure as StorageError {
            throw failure
        } catch KeychainError.invalidData {
            throw StorageError.Corrupt
        } catch { throw StorageError.Failed }
    }
}
