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
    private let keychain: Keychain
    private let package: String
    private let group: String

    init(package: String, keychain: Keychain, appGroup: String) {
        self.keychain = keychain
        self.package = package
        group = appGroup
    }

    private func installation(create: Bool) throws -> UUID? {
        guard
            let root = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group)
        else { throw StorageError.Failed }
        var directory = root.appending(path: "global")
        let marker = directory.appending(path: "installation")
        do {
            let data = try Data(contentsOf: marker)
            guard let id = UUID(uuidString: String(decoding: data, as: UTF8.self))
            else { throw StorageError.Corrupt }
            return id
        } catch CocoaError.fileReadNoSuchFile {
            guard create else { return nil }
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try directory.setResourceValues(attributes)
            let id = UUID()
            try Data(id.uuidString.utf8).write(
                to: marker, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return id
        }
    }

    private func key(_ item: AccountItem, installation: UUID) -> KeychainItem {
        let service = package + ".account." + installation.uuidString
        switch item {
        case .index: return keychain.item(service: service, key: "index")
        case .login(let id): return keychain.item(service: service + ".login", key: id)
        case .signup(let id):
            return Keychain(group: keychain.group, access: .whenUnlocked)
                .item(service: service + ".signup", key: id)
        }
    }

    func read(item: AccountItem) throws -> Data? {
        try access {
            guard let id = try installation(create: false) else { return nil }
            return try key(item, installation: id).read()
        }
    }

    func write(item: AccountItem, bytes: Data) throws {
        try access {
            guard let id = try installation(create: true) else { throw StorageError.Failed }
            try key(item, installation: id).write(bytes)
        }
    }

    func remove(item: AccountItem) throws {
        try access {
            guard let id = try installation(create: false) else { return }
            try key(item, installation: id).remove()
        }
    }

    private func access<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch KeychainError.status(errSecInteractionNotAllowed) {
            throw StorageError.Locked
        } catch CocoaError.fileReadNoPermission {
            throw StorageError.Locked
        } catch let failure as StorageError {
            throw failure
        } catch KeychainError.invalidData {
            throw StorageError.Corrupt
        } catch { throw StorageError.Failed }
    }
}
