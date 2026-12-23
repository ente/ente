import EnteAccounts
import Foundation

@MainActor
final class AccountModel: ObservableObject {
    @Published private(set) var snapshot: AccountSnapshot?
    @Published private(set) var authentication: Authentication? {
        willSet { authentication?.retire() }
    }
    @Published private(set) var loading = false
    @Published var error: Failure?
    @Published var revocationFailed = false
    private let store: LoginStore
    private let server: String?

    struct Failure {
        let message: String
        let damagedLogin: SavedLogin?
    }

    var logins: [SavedLogin] { snapshot?.logins ?? [] }
    var activeLogin: SavedLogin? {
        logins.first { $0.id == snapshot?.selected && !$0.paused }
    }

    init(store: LoginStore, server: String?) {
        self.store = store
        self.server = server
    }

    func restore() async { await update() }

    func finishAuthentication(_ form: Authentication) async {
        guard authentication === form else { return }
        await update {
            if let id = form.resumedLoginID, id != snapshot?.selected {
                try await store.select(id)
            }
        }
    }

    func closeForm() {
        authentication = nil
        Task { await restore() }
    }

    func devices(for login: SavedLogin) async throws -> [DeviceSession] {
        do {
            return try await store.devices(login.id)
        } catch AuthenticationError.RestartRequired {
            if !Task.isCancelled && activeLogin?.id == login.id {
                snapshot = try await store.snapshot()
            }
            throw AuthenticationError.RestartRequired
        }
    }

    func recoveryWords(for login: SavedLogin) async throws -> String {
        try await store.recoveryWords(login.id)
    }

    func addAccount() {
        error = nil
        authentication = Authentication(
            store: store, server: server, allowsSignup: snapshot?.signup == nil)
    }

    func reauthenticate(_ login: SavedLogin) {
        addAccount()
        authentication?.resume(.login, id: login.id, email: login.email)
    }

    func resumeSignup() {
        guard let pending = snapshot?.signup else { return }
        addAccount()
        authentication?.resume(.signup, id: pending.id, email: pending.email)
    }

    func select(_ login: SavedLogin) async {
        if login.paused {
            reauthenticate(login)
        } else {
            await update {
                do {
                    try await store.select(login.id)
                } catch AuthenticationError.Corrupt {
                    self.error = Failure(
                        message: Strings.damagedLogin(login.email), damagedLogin: login)
                }
            }
        }
    }

    func logout(_ id: String) async {
        await update {
            guard let revocation = try await store.logout(id) else { return }
            Task {
                do { try await revocation.value } catch { revocationFailed = true }
            }
        }
    }

    private func update(_ operation: () async throws -> Void = {}) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        authentication = nil
        error = nil
        do {
            try await operation()
            snapshot = nil
            let next = try await store.snapshot()
            snapshot = next
            if next.logins.isEmpty && next.signup == nil { addAccount() }
        } catch {
            self.error = Failure(message: Self.storageMessage(error), damagedLogin: nil)
        }
    }

    static func storageMessage(_ error: Error) -> String {
        switch error {
        case AuthenticationError.Locked: Strings.unlockDevice
        case AuthenticationError.Corrupt: Strings.savedAccountsDamaged
        case AuthenticationError.RestartRequired: Strings.sessionExpired
        default: Strings.savedAccountsUnavailable
        }
    }
}
