import EnteAccounts
import EnteAccountsFlow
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

    static let widgetTask = "com.ente.space.widget-refresh"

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
    let push: SpacePushController
    private let logins: LoginStore
    private let appGroup: String
    private let server: String?
    private var saved: SavedLogin?
    private var login: SpaceLogin?
    private let widgetRefresh = WidgetRefresh(task: widgetTask, kinds: [FriendWidget.kind])

    var hasProfile: Bool { space != nil }
    var hasSavedLogin: Bool { saved != nil }

    private var unconfirmedKey: String? {
        get { UserDefaults.standard.string(forKey: "SpaceUnconfirmedRecoveryKey") }
        set { UserDefaults.standard.set(newValue, forKey: "SpaceUnconfirmedRecoveryKey") }
    }

    init(model: SpaceModel, push: SpacePushController, server: String?) {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String,
            let group = info?["AccountKeychainGroup"] as? String,
            let appGroup = info?["AccountAppGroup"] as? String
        else { preconditionFailure("Missing Space account configuration") }
        let keychain = Keychain(group: group, access: .afterFirstUnlock)
        self.model = model
        self.push = push
        self.server = server
        self.appGroup = appGroup
        self.logins = LoginStore(
            package: "com.ente.space", version: version,
            passkeyRedirect: "entespace://passkey", keychain: keychain, appGroup: appGroup)
    }

    func start() async {
        let starting = starting ?? Task { await openSavedLogin() }
        self.starting = starting
        await starting.value
    }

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
            async let widget: Void = model.restoreWidget()
            saved = try await logins.snapshot().current
            await widget
            guard let saved else {
                push.retryPendingLogoutCleanup()
                stage = .welcome
                return
            }
            guard unconfirmedKey != saved.id else {
                stage = .recoveryKey(saved)
                return
            }
            guard !saved.paused else {
                push.retryPendingLogoutCleanup()
                stage = .signInAgain(saved)
                return
            }
            let restored = try await Task.detached { [self] in
                try spaceRestore(
                    logins: logins.rustStore, loginId: saved.id, root: spaceRoot()
                ).map { ($0, $0.cachedSpace()) }
            }.value
            guard let (login, cached) = restored else { return try await setUp(saved) }
            self.login = login
            if let cached {
                await goHome(login, as: cached)
                await refresh()
            } else {
                try await enter(login)
            }
        }
    }

    func refreshWidget() async {
        await widgetRefresh.request(after: 30 * 60)
        let (done, end) = AsyncStream.makeStream(of: Never.self)
        Task {
            await open()
            await opening?.value
            await model.finishWidget()
            await scheduleWidgetRefresh()
            end.finish()
        }
        // Uncancellable Rust calls can outlive BGTask expiration; wait on a cancellable stream.
        for await _ in done {}
    }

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

    func handlePasskeyReturn() {
        if case .authenticating(let form) = stage { form.checkPasskey() }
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
        let current = try await call {
            try await $0.saveProfile(name: name, username: username, avatar: picture)
        }
        show(current)
        if stage != .home, let login { await goHome(login, as: current) }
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
        let previous = login
        login = nil
        space = nil
        stage = .leaving
        push.onSignOut(previous: previous)
        await model.forgetWidget()
        unconfirmedKey = nil
        await attempt { [self] in
            let root = try await Task.detached { [self] in try spaceRoot() }.value
            for login in try await logins.snapshot().logins {
                try await Task.detached { try spaceRemove(loginId: login.id, root: root) }.value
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
        let root = try await Task.detached { [self] in try spaceRoot() }.value
        let login = try await spaceSignIn(
            logins: logins.rustStore, loginId: saved.id, root: root)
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
        await model.attach(login, as: space, runtime: self)
        guard self.login === login else { return }
        show(space)
        if let saved {
            push.attach(
                login: login,
                loginId: saved.id,
                mySpaceId: space.id,
                onForegroundEvent: { [weak model] event in
                    model?.refreshForPush(event)
                },
                fetchAvatar: { [weak model] id in
                    try await model?.pictures.jpeg(id, edge: 128)
                })
        }
        stage = .home
        isOpening = true
        opening = Task {
            try? await model.refresh()
            isOpening = false
        }
    }

    func syncPushContacts(_ friends: [Friend]) {
        guard let loginId = saved?.id else { return }
        let contacts = friends.map { friend in
            PushContact(
                id: friend.person.id, name: friend.person.name, picture: friend.person.picture)
        }
        push.syncContacts(loginId: loginId, contacts: contacts)
    }

    private func show(_ space: Person) {
        self.space = space
        model.show(space)
    }

    nonisolated private func spaceRoot() throws -> String {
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
        let previous = login
        login = nil
        space = nil
        push.onSignOut(previous: previous)
        stage = .signInAgain(saved)
    }

    static func message(_ error: Error) -> String {
        if let auth = error as? AuthenticationError { return auth.storageMessage }
        switch error {
        case SpaceError.Network: return AccountError.offline.message
        case SpaceError.Locked, KeychainError.status(errSecInteractionNotAllowed):
            return AccountError.storageLocked.message
        default: return AccountError.unavailable.message
        }
    }
}

extension AccountSnapshot {
    fileprivate var current: SavedLogin? { logins.first { $0.id == selected } ?? logins.last }
}
