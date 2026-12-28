import EnteAccounts
import Foundation

// What the runtime asks of the login store and of Space, so that a test can answer instead.
protocol LoginVault: Sendable {
    func snapshot() async throws -> AccountSnapshot
    func recoveryWords(_ id: String) async throws -> String
    func logout(_ id: String) async throws -> Task<Void, Error>?
    func authFlow() -> RustAuthentication
}

extension LoginStore: LoginVault {}

protocol SpaceDoor: Sendable {
    func signIn(_ saved: SavedLogin) async throws -> SpaceLogin
    func restore(_ saved: SavedLogin) async throws -> SpaceLogin?
    func cachedSpace(_ login: SpaceLogin) async -> Person?
    func remove(_ saved: SavedLogin) async throws
}

struct SpaceSessions: SpaceDoor {
    let logins: LoginStore
    let appGroup: String

    func signIn(_ saved: SavedLogin) async throws -> SpaceLogin {
        try await spaceSignIn(
            logins: logins.rustStore, loginId: saved.id, root: root())
    }

    func restore(_ saved: SavedLogin) async throws -> SpaceLogin? {
        try spaceRestore(
            logins: logins.rustStore, loginId: saved.id, root: root())
    }

    func cachedSpace(_ login: SpaceLogin) async -> Person? { login.cachedSpace() }

    func remove(_ saved: SavedLogin) async throws {
        try spaceRemove(loginId: saved.id, root: root())
    }

    private func root() throws -> String {
        guard
            let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: appGroup)
        else { throw SpaceError.Failed }
        var root = container.appending(path: "space")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try root.setResourceValues(attributes)
        return root.path
    }
}
