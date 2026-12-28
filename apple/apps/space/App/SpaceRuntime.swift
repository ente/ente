import EnteAccounts
import EnteKeychain
import EnteWidgets
import Foundation
import Observation

@MainActor
@Observable
final class SpaceRuntime {
    enum Stage: Equatable {
        case starting
        case welcome
        case unfinishedSignup(PendingSignup)
        case authenticating(Authentication)
        case recoveryKey(SavedLogin)
        case settingUp
        case profileSetup
        case home
        case leaving
        case signInAgain(SavedLogin)
        case failed(Failure)

        var isSignedOut: Bool {
            switch self {
            case .welcome, .signInAgain: true
            default: false
            }
        }
    }

    struct Failure: Equatable {
        let message: String
        let retry: @MainActor () async -> Void

        static func == (one: Self, other: Self) -> Bool { one.message == other.message }
    }

    private(set) var stage = Stage.starting {
        didSet {
            if case .authenticating(let form) = oldValue { form.retire() }
            if stage.isSignedOut || oldValue == .home && stage != .home {
                model.detach()
                widgetRefresh.cancel()
            }
        }
    }
    private var space: Person?
    private var starting: Task<Void, Never>?
    private var opening: Task<Void, Never>?
    private var isOpening = false

    private let model: SpaceModel
    private let logins: any LoginVault
    private let sessions: any SpaceDoor
    private let server: String?
    private let defaults: UserDefaults
    private var saved: SavedLogin?
    private var login: SpaceLogin?

    var hasProfile: Bool { space != nil }

    var hasSavedLogin: Bool { saved != nil }

    // The words are only shown here, so a new account is not set up before they are confirmed.
    private var unconfirmedKey: String? {
        get { defaults.string(forKey: "SpaceUnconfirmedRecoveryKey") }
        set { defaults.set(newValue, forKey: "SpaceUnconfirmedRecoveryKey") }
    }

    init(
        model: SpaceModel, server: String?, logins: any LoginVault, sessions: any SpaceDoor,
        defaults: UserDefaults
    ) {
        self.model = model
        self.server = server
        self.logins = logins
        self.sessions = sessions
        self.defaults = defaults
    }

    convenience init(model: SpaceModel, server: String?) {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String,
            let group = info?["AccountKeychainGroup"] as? String,
            let appGroup = info?["AccountAppGroup"] as? String
        else { preconditionFailure("Missing Space account configuration") }
        let keychain = Keychain(group: group, access: .afterFirstUnlock)
        let logins = LoginStore(
            package: "io.ente.space", version: version,
            // TODO: Switch to a dedicated Space callback once Accounts web accepts it.
            passkeyRedirect: "ente-cli://passkey", keychain: keychain, appGroup: appGroup)
        self.init(
            model: model, server: server, logins: logins,
            sessions: SpaceSessions(logins: logins, appGroup: appGroup),
            defaults: .standard)
    }

    // The window and a background refresh can both ask for this first.
    func start() async {
        let starting = starting ?? Task { await openSavedLogin() }
        self.starting = starting
        await starting.value
    }

    // A background refresh can have gone through `start` hours before there was a window, so what
    // it left behind may be old.
    func open() async {
        let isLate = starting != nil
        await start()
        guard isLate else { return }
        switch stage {
        case .failed(let failure): await failure.retry()
        case .home where !isOpening: try? await model.refresh()
        default: break
        }
    }

    private func openSavedLogin() async {
        await attempt { [self] in
            saved = try await logins.snapshot().current
            guard let saved else {
                stage = .welcome
                return
            }
            guard unconfirmedKey != saved.id else {
                stage = .recoveryKey(saved)
                return
            }
            guard !saved.paused else {
                stage = .signInAgain(saved)
                return
            }
            guard let login = try await sessions.restore(saved) else {
                return try await setUp(saved)
            }
            self.login = login
            if let cached = await sessions.cachedSpace(login) {
                await goHome(login, as: cached)
                await refresh()
            } else {
                try await enter(login)
            }
        }
    }

    static let widgetTask = "io.ente.space.demo.widget-refresh"

    private let widgetRefresh = WidgetRefresh(task: widgetTask, kinds: [FriendWidget.kind])

    func refreshWidget() async {
        // iOS can cut a run short, so the next one is asked for before anything slow.
        await widgetRefresh.request(after: 30 * 60)
        let (done, end) = AsyncStream.makeStream(of: Never.self)
        Task {
            await open()
            await opening?.value
            await model.finishWidget()
            await scheduleWidgetRefresh()
            end.finish()
        }
        // Calls into Rust cannot be cancelled. Waiting for them can, and iOS wants an answer.
        for await _ in done {}
    }

    // A launch that failed is tried again by the next refresh.
    var needsWidgetRefresh: Bool {
        !stage.isSignedOut && (stage != .home || !model.widgetIDs.isEmpty)
    }

    func scheduleWidgetRefresh() async {
        if needsWidgetRefresh {
            await widgetRefresh.request(after: 30 * 60)
        } else {
            widgetRefresh.cancel()
        }
    }

    func createAccount() async {
        await attempt { [self] in
            if let pending = try await logins.snapshot().signup {
                stage = .unfinishedSignup(pending)
            } else {
                authenticate(.signup, allowsSignup: true)
            }
        }
    }

    func signIn() async {
        await attempt { [self] in
            let pending = try await logins.snapshot().signup
            authenticate(.login, allowsSignup: pending == nil)
        }
    }

    func signInAgain() {
        guard let saved else { return }
        authenticate(.login, allowsSignup: false)
            .resume(.login, id: saved.id, email: saved.email)
    }

    func resumeSignup(_ pending: PendingSignup) {
        authenticate(.signup, allowsSignup: false)
            .resume(.signup, id: pending.id, email: pending.email)
    }

    func discardSignup(_ pending: PendingSignup) async {
        await attempt { [self] in
            _ = try await logins.logout(pending.id)
            stage = .welcome
        }
    }

    func changeEmail(_ form: Authentication) {
        authenticate(form.mode, email: form.state.email, allowsSignup: form.allowsSignup)
    }

    func closePage() { stage = saved.map(Stage.signInAgain) ?? .welcome }

    func recoveryWords(_ saved: SavedLogin) async throws -> String {
        try await logins.recoveryWords(saved.id)
    }

    func confirmRecoveryKey(_ saved: SavedLogin) async {
        unconfirmedKey = nil
        await attempt { [self] in try await setUp(saved) }
    }

    func usernameAvailable(_ username: String) async throws -> Bool {
        try await call { try await $0.usernameAvailable(username: username) }
    }

    func saveProfile(name: String, username: String, picture: AvatarChange) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            var current: Person
            if let space {
                current = space
            } else {
                current = try await call {
                    try await $0.createSpace(username: username, name: name)
                }
                show(current)
            }
            if current.username != username || current.name != name || picture != .keep {
                current = try await call {
                    try await $0.updateProfile(name: name, username: username, avatar: picture)
                }
                show(current)
            }
            if stage != .home, let login { await goHome(login, as: current) }
        } catch SpaceError.SpaceExists {
            guard let login else { return }
            await attempt { [self] in try await enter(login) }
        }
    }

    func refresh() async {
        guard let login else { return }
        let known = space
        do {
            let latest = try await call { try await $0.space() }
            guard self.login === login, space == known else { return }
            if let latest {
                show(latest)
            } else {
                space = nil
                stage = .profileSetup
            }
        } catch {}
    }

    func logOut() async {
        guard saved != nil, stage != .leaving else { return }
        login = nil
        space = nil
        stage = .leaving
        model.forgetWidget()
        unconfirmedKey = nil
        // This device forgets the person before the server is asked for anything, so an app that
        // is closed halfway does not come back signed in.
        await attempt { [self] in
            for login in try await logins.snapshot().logins {
                try await sessions.remove(login)
                _ = try await logins.logout(login.id)
            }
            saved = nil
            stage = .welcome
        }
    }

    @discardableResult
    private func authenticate(
        _ mode: Authentication.Mode, email: String = "", allowsSignup: Bool
    ) -> Authentication {
        let form = Authentication(
            store: logins, server: server, allowsSignup: allowsSignup, mode: mode, email: email
        ) { [weak self] form in Task { await self?.finish(form) } }
        stage = .authenticating(form)
        return form
    }

    private func finish(_ form: Authentication) async {
        guard stage == .authenticating(form) else { return }
        await attempt { [self] in
            saved = try await logins.snapshot().current
            guard let saved else { return }
            if form.mode == .signup {
                unconfirmedKey = saved.id
                stage = .recoveryKey(saved)
            } else {
                try await setUp(saved)
            }
        }
    }

    private func setUp(_ saved: SavedLogin) async throws {
        stage = .settingUp
        let login = try await sessions.signIn(saved)
        self.login = login
        await attempt { [self] in try await enter(login) }
    }

    private func enter(_ login: SpaceLogin) async throws {
        stage = .settingUp
        if let space = try await login.space() {
            await goHome(login, as: space)
        } else {
            stage = .profileSetup
        }
    }

    private func goHome(_ login: SpaceLogin, as space: Person) async {
        await model.attach(LiveSpace(runtime: self, login: login))
        guard self.login === login else { return }
        show(space)
        stage = .home
        isOpening = true
        opening = Task {
            try? await model.refresh()
            isOpening = false
        }
    }

    private func show(_ space: Person) {
        self.space = space
        model.show(SpacePerson(space))
    }

    private func call<T>(_ work: (SpaceLogin) async throws -> T) async throws -> T {
        guard let login else { throw SpaceError.SignedOut }
        return try await call(login, work)
    }

    func call<T>(_ login: SpaceLogin, _ work: (SpaceLogin) async throws -> T) async throws -> T {
        do { return try await work(login) } catch SpaceError.SignedOut {
            if self.login === login { askToSignInAgain() }
            throw SpaceError.SignedOut
        }
    }

    private func attempt(_ work: @escaping @MainActor () async throws -> Void) async {
        do { try await work() } catch SpaceError.SignedOut, SpaceError.Unreadable {
            askToSignInAgain()
        } catch {
            stage = .failed(
                Failure(message: Self.message(error)) {
                    guard case .failed = self.stage else { return }
                    self.stage = .settingUp
                    await self.attempt(work)
                })
        }
    }

    private func askToSignInAgain() {
        guard let saved else { return }
        login = nil
        space = nil
        stage = .signInAgain(saved)
    }

    static func message(_ error: Error) -> String {
        switch error {
        case SpaceError.Network: Strings.offline
        case SpaceError.Locked, AuthenticationError.Locked,
            KeychainError.status(errSecInteractionNotAllowed):
            Strings.unlockDevice
        case AuthenticationError.DamagedLogin: Strings.damagedLogin
        case AuthenticationError.Corrupt: Strings.savedAccountsDamaged
        case AuthenticationError.Storage: Strings.savedAccountsUnavailable
        default: Strings.somethingWentWrongPleaseTryAgain
        }
    }
}

extension AccountSnapshot {
    fileprivate var current: SavedLogin? { logins.first { $0.id == selected } ?? logins.last }
}
