import EnteAccounts
import Foundation

@MainActor
final class AccountModel: ObservableObject {
    @Published private(set) var snapshot: AccountSnapshot?
    @Published private(set) var authentication: Authentication? {
        willSet { authentication?.retire() }
    }
    @Published private(set) var loading = false
    @Published private(set) var error: Failure?
    // TODO: Persist this in the app preference store once it is settled, not in the login store.
    @Published private(set) var showsNewRecoveryKey = false
    private let store: LoginStore
    private let server: String?

    struct Failure {
        let message: String
        let damagedLogin: SavedLogin?
    }

    var logins: [SavedLogin] { snapshot?.logins ?? [] }
    var hasAccounts: Bool { !logins.isEmpty || snapshot?.signup != nil }
    var activeLogin: SavedLogin? {
        logins.first { $0.id == snapshot?.selected && !$0.paused }
    }

    init(store: LoginStore, server: String?) {
        self.store = store
        self.server = server
    }

    func restore() async { await update() }

    private func finishAuthentication(_ form: Authentication) async {
        guard authentication === form else { return }
        await update {
            if form.mode == .login, let id = form.resumedID, id != snapshot?.selected {
                try await store.select(id)
            }
        }
        showsNewRecoveryKey = form.mode == .signup
    }

    func closeForm() {
        authentication = nil
        Task { await restore() }
    }

    func changeEmail() {
        guard let form = authentication else { return }
        startForm(mode: form.mode, email: form.state.email)
    }

    func dismissError() { error = nil }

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

    func dismissNewRecoveryKey() { showsNewRecoveryKey = false }

    func addAccount() { startForm() }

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
                } catch AuthenticationError.DamagedLogin {
                    self.error = Failure(
                        message: Strings.removeDamagedLogin(login.email), damagedLogin: login)
                }
            }
        }
    }

    func logout(_ id: String) async {
        await update {
            guard let revocation = try await store.logout(id) else { return }
            Task {
                do { try await revocation.value } catch {
                    self.error = Failure(
                        message: Strings.revocationFailed, damagedLogin: nil)
                }
            }
        }
    }

    private func startForm(mode: Authentication.Mode = .login, email: String = "") {
        authentication = Authentication(
            store: store, server: server, allowsSignup: snapshot?.signup == nil, mode: mode,
            email: email
        ) { [weak self] form in Task { await self?.finishAuthentication(form) } }
    }

    private func update(_ operation: () async throws -> Void = {}) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        error = nil
        do {
            try await operation()
            do { snapshot = try await store.snapshot() } catch {
                snapshot = nil
                throw error
            }
            authentication = nil
            if !hasAccounts { addAccount() }
        } catch {
            authentication = nil
            self.error = Failure(message: Self.storageMessage(error), damagedLogin: nil)
        }
    }

    static func storageMessage(_ error: Error) -> String {
        switch error {
        case AuthenticationError.Locked: Strings.unlockDevice
        case AuthenticationError.DamagedLogin: Strings.damagedLogin
        case AuthenticationError.Corrupt: Strings.savedAccountsDamaged
        case AuthenticationError.RestartRequired: Strings.sessionExpired
        default: Strings.savedAccountsUnavailable
        }
    }
}
