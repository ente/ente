import EnteAccounts
import Foundation
import Testing

@testable import Space

@MainActor
final class Gate {
    private var entered: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?
    private var isEntered = false
    private var isReleased = false

    func arrive() async {
        isEntered = true
        entered?.resume()
        entered = nil
        guard !isReleased else { return }
        await withCheckedContinuation { release = $0 }
    }

    func waitUntilEntered() async {
        guard !isEntered else { return }
        await withCheckedContinuation { entered = $0 }
    }

    func open() {
        isReleased = true
        release?.resume()
        release = nil
    }
}

@MainActor
private final class EventLog {
    var entries: [String] = []
}

private final class FakeSpaceLogin: SpaceLogin, @unchecked Sendable {
    var cached: Person?
    var remote: Person?
    var spaceError: (any Error)?
    var feedPosts: [Post] = []
    var feedGate: Gate?
    private(set) var feedCalls = 0

    init(
        cached: Person? = nil,
        remote: Person? = Person(id: "noor", username: "noor", name: "Noor", picture: nil)
    ) {
        self.cached = cached
        self.remote = remote
        super.init(noHandle: .init())
    }

    required init(unsafeFromHandle handle: UInt64) {
        super.init(unsafeFromHandle: handle)
    }

    override func cachedSpace() -> Person? { cached }

    override func space() async throws -> Person? {
        if let spaceError { throw spaceError }
        return remote
    }

    override func cachedFeed() -> [Post]? { nil }
    override func cachedOwnPosts() -> [Post]? { nil }
    override func cachedPeople() -> People? { nil }
    override func markFeedSeen() {}

    override func feed(cursor: String?) async throws -> Feed {
        feedCalls += 1
        if let gate = feedGate {
            feedGate = nil
            await gate.arrive()
        }
        return Feed(posts: feedPosts, next: nil)
    }

    override func people() async throws -> People {
        People(friends: [], requests: [], sent: [])
    }
}

private final class FakeAuthentication: RustAuthentication, @unchecked Sendable {
    let complete: @Sendable () -> Void

    init(complete: @escaping @Sendable () -> Void) {
        self.complete = complete
        super.init(noHandle: .init())
    }

    required init(unsafeFromHandle handle: UInt64) { fatalError("Only made by hand") }

    override func cancel() {}

    override func signup(email: String, server: String?) async throws -> AuthenticationStep {
        complete()
        return .complete
    }

    override func login(email: String, server: String?) async throws -> AuthenticationStep {
        complete()
        return .complete
    }
}

private final class FakeLogins: LoginVault, @unchecked Sendable {
    var logins: [SavedLogin]
    var selectedID: String?
    var next: SavedLogin?
    var onLogout: (@MainActor (String) async throws -> Void)?

    init(logins: [SavedLogin] = [], selectedID: String? = nil) {
        self.logins = logins
        self.selectedID = selectedID ?? logins.last?.id
    }

    func snapshot() async throws -> AccountSnapshot {
        AccountSnapshot(logins: logins, signup: nil, selected: selectedID)
    }

    func logout(_ id: String) async throws -> Task<Void, Error>? {
        try await onLogout?(id)
        logins.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
        return nil
    }

    func recoveryWords(_ id: String) async throws -> String { "one two three" }

    func authFlow() -> RustAuthentication {
        FakeAuthentication { [self] in
            logins += [next].compactMap(\.self)
            selectedID = next?.id
        }
    }
}

private final class FakeSessions: SpaceDoor, @unchecked Sendable {
    var restored: [String: SpaceLogin] = [:]
    var onSignIn: (@MainActor (String) async throws -> SpaceLogin)?
    var onRestore: (@MainActor (String) async throws -> SpaceLogin?)?
    var onRemove: (@MainActor (String) async throws -> Void)?
    private(set) var restoreIDs: [String] = []
    private(set) var signInIDs: [String] = []
    private(set) var removedIDs: [String] = []

    func signIn(_ saved: SavedLogin) async throws -> SpaceLogin {
        signInIDs.append(saved.id)
        if let onSignIn { return try await onSignIn(saved.id) }
        return FakeSpaceLogin()
    }

    func restore(_ saved: SavedLogin) async throws -> SpaceLogin? {
        restoreIDs.append(saved.id)
        if let onRestore { return try await onRestore(saved.id) }
        return restored[saved.id]
    }

    func cachedSpace(_ login: SpaceLogin) async -> Person? { login.cachedSpace() }

    func remove(_ saved: SavedLogin) async throws {
        removedIDs.append(saved.id)
        try await onRemove?(saved.id)
    }
}

private func savedLogin(
    _ id: String, email: String = "noor@example.com", paused: Bool = false
) -> SavedLogin {
    SavedLogin(id: id, server: "https://api.ente.io", userId: 1, paused: paused, email: email)
}

private func samplePost(_ id: Int64) -> Post {
    Post(
        id: id,
        author: Person(id: "mira", username: "mirawalks", name: "Mira", picture: nil),
        caption: nil,
        photos: [Photo(picture: "p/\(id)", width: 100, height: 100, video: false, thumbHash: nil)],
        createdAtMs: id * 1000, liked: false, likes: 0, comments: 0, fresh: false, readable: true)
}

private let ownSpace = Person(id: "noor", username: "noor", name: "Noor", picture: nil)

extension UserDefaults {
    fileprivate static var scratch: UserDefaults {
        guard let defaults = UserDefaults(suiteName: UUID().uuidString) else {
            preconditionFailure("A new name is always free")
        }
        return defaults
    }
}

@MainActor
private func runtime(
    _ logins: FakeLogins, _ sessions: FakeSessions, model: SpaceModel? = nil,
    defaults: UserDefaults = .scratch
) -> SpaceRuntime {
    SpaceRuntime(
        model: model ?? SpaceModel(live: .scratch), server: nil, logins: logins,
        sessions: sessions, defaults: defaults)
}

@MainActor
private func settle(until isTrue: () -> Bool) async {
    for _ in 0..<10_000 where !isTrue() { await Task.yield() }
    #expect(isTrue())
}

@MainActor
private func complete(_ runtime: SpaceRuntime) throws {
    guard case .authenticating(let form) = runtime.stage else {
        Issue.record("There is no form to fill in")
        return
    }
    form.updateEmail("noor@example.com")
    form.agreeToTerms(true)
    form.submit()
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SpaceRuntimeTests {
    @Test func theRecoveryKeyIsShownUntilItIsConfirmed() async throws {
        let defaults = UserDefaults.scratch
        let saved = savedLogin("new")
        let logins = FakeLogins()
        logins.next = saved
        let sessions = FakeSessions()
        let joining = runtime(logins, sessions, defaults: defaults)
        await joining.start()
        await joining.createAccount()
        try complete(joining)
        await settle { joining.stage == .recoveryKey(saved) }
        for _ in 0..<2 {
            let relaunched = runtime(logins, sessions, defaults: defaults)
            await relaunched.start()
            #expect(relaunched.stage == .recoveryKey(saved))
        }
        #expect(sessions.restoreIDs.isEmpty && sessions.signInIDs.isEmpty)

        let confirming = runtime(logins, sessions, defaults: defaults)
        await confirming.start()
        await confirming.confirmRecoveryKey(saved)
        #expect(confirming.stage == .home && sessions.signInIDs == [saved.id])
        let relaunched = runtime(logins, sessions, defaults: defaults)
        await relaunched.start()
        #expect(relaunched.stage == .home)
    }

    @Test func aLoginWithoutASpaceSessionIsSetUp() async {
        let saved = savedLogin("one")
        let sessions = FakeSessions()
        let fresh = runtime(FakeLogins(logins: [saved]), sessions)
        await fresh.start()
        #expect(sessions.signInIDs == [saved.id] && fresh.stage == .home)

        let spent = FakeSessions()
        spent.onSignIn = { _ in throw SpaceError.SignedOut }
        let ended = runtime(FakeLogins(logins: [saved]), spent)
        await ended.start()
        #expect(ended.stage == .signInAgain(saved))

        let paused = savedLogin("two", paused: true)
        let untouched = FakeSessions()
        let waiting = runtime(FakeLogins(logins: [paused]), untouched)
        await waiting.start()
        #expect(waiting.stage == .signInAgain(paused))
        #expect(untouched.restoreIDs.isEmpty && untouched.signInIDs.isEmpty)
    }

    @Test func aSessionThatTheServerEndedAsksForANewSignInWithoutTheServer() async {
        let saved = savedLogin("one")
        let sessions = FakeSessions()
        sessions.onRestore = { _ in throw SpaceError.SignedOut }
        let model = SpaceModel(live: .scratch)
        let runtime = runtime(FakeLogins(logins: [saved]), sessions, model: model)
        await runtime.start()
        #expect(runtime.stage == .signInAgain(saved) && sessions.signInIDs.isEmpty)
        #expect(model.posts.isEmpty && model.phase == .opening)
    }

    @Test func aWindowTriesAgainOnlyWhatABackgroundLaunchLeftBehind() async {
        let saved = savedLogin("one")
        let sessions = FakeSessions()
        sessions.onSignIn = { _ in throw SpaceError.Network }
        let first = runtime(FakeLogins(logins: [saved]), sessions)
        await first.open()
        guard case .failed = first.stage else {
            Issue.record("An offline launch did not fail")
            return
        }
        #expect(sessions.signInIDs.count == 1)

        let late = runtime(FakeLogins(logins: [saved]), sessions)
        await late.start()
        sessions.onSignIn = nil
        await late.open()
        #expect(late.stage == .home)
    }

    @Test func aWindowRefreshesWhatABackgroundLaunchReadHoursAgo() async throws {
        let saved = savedLogin("one")
        let gate = Gate()
        let login = FakeSpaceLogin(cached: ownSpace, remote: ownSpace)
        login.feedPosts = [samplePost(1)]
        login.feedGate = gate
        let sessions = FakeSessions()
        sessions.restored[saved.id] = login
        let model = SpaceModel(live: .scratch)
        let runtime = runtime(FakeLogins(logins: [saved]), sessions, model: model)
        await runtime.start()
        await gate.waitUntilEntered()
        await runtime.open()
        #expect(login.feedCalls == 1)

        gate.open()
        while model.posts.isEmpty { await Task.yield() }
        for _ in 0..<20 { await Task.yield() }
        login.feedPosts = [samplePost(2)]
        await runtime.open()
        #expect(login.feedCalls == 2 && model.posts.map(\.id) == ["2"])
    }

    @Test func loggingOutForgetsThePersonHereFirst() async {
        let older = savedLogin("older")
        let saved = savedLogin("one")
        let events = EventLog()
        let login = FakeSpaceLogin()
        let logins = FakeLogins(logins: [older, saved], selectedID: saved.id)
        logins.onLogout = { events.entries.append("logout \($0)") }
        let sessions = FakeSessions()
        sessions.restored[saved.id] = login
        sessions.onRemove = { events.entries.append("remove \($0)") }
        let defaults = UserDefaults.scratch
        let runtime = runtime(logins, sessions, defaults: defaults)
        await runtime.start()
        #expect(sessions.restoreIDs == [saved.id] && runtime.stage == .home)

        await runtime.logOut()
        #expect(
            events.entries == [
                "remove older", "logout older", "remove one", "logout one",
            ])
        #expect(logins.logins.isEmpty && runtime.stage == .welcome && !runtime.hasSavedLogin)
    }

    @Test func signingInAfterLogoutOnlyOpensTheNewAccount() async throws {
        let saved = savedLogin("one")
        let logins = FakeLogins(logins: [saved])
        let sessions = FakeSessions()
        sessions.restored[saved.id] = FakeSpaceLogin()
        let runtime = runtime(logins, sessions)
        await runtime.start()
        await runtime.logOut()
        #expect(runtime.stage == .welcome)
        logins.next = savedLogin("two")
        await runtime.signIn()
        try complete(runtime)
        await settle { runtime.stage == .home }
        #expect(sessions.signInIDs == ["two"])
    }

    @Test func aFailedLaunchCanBeLoggedOutOf() async {
        let saved = savedLogin("one")
        let sessions = FakeSessions()
        sessions.onSignIn = { _ in throw SpaceError.Network }
        let logins = FakeLogins(logins: [saved])
        let runtime = runtime(logins, sessions)
        await runtime.start()
        guard case .failed = runtime.stage else {
            Issue.record("An offline launch did not fail")
            return
        }
        #expect(runtime.hasSavedLogin)
        await runtime.logOut()
        #expect(runtime.stage == .welcome && !runtime.hasSavedLogin)
        #expect(sessions.removedIDs == [saved.id] && logins.logins.isEmpty)
    }

    @Test func aBackgroundRefreshTriesAFailedLaunchAgain() async {
        let sessions = FakeSessions()
        sessions.onSignIn = { _ in throw SpaceError.Network }
        let runtime = runtime(FakeLogins(logins: [savedLogin("one")]), sessions)
        await runtime.refreshWidget()
        #expect(sessions.signInIDs.count == 1 && runtime.needsWidgetRefresh)
        await runtime.refreshWidget()
        #expect(sessions.signInIDs.count == 2 && runtime.needsWidgetRefresh)
        sessions.onSignIn = nil
        await runtime.refreshWidget()
        #expect(runtime.stage == .home && !runtime.needsWidgetRefresh)
        await runtime.logOut()
        #expect(!runtime.needsWidgetRefresh)
    }

    @Test func aFailedLaunchRetriesOnce() async {
        let saved = savedLogin("one")
        let gate = Gate()
        let sessions = FakeSessions()
        sessions.onSignIn = { _ in
            if sessions.signInIDs.count == 1 { throw SpaceError.Network }
            await gate.arrive()
            return FakeSpaceLogin()
        }
        let runtime = runtime(FakeLogins(logins: [saved]), sessions)
        await runtime.start()
        guard case .failed(let failure) = runtime.stage else {
            Issue.record("An offline launch did not fail")
            return
        }
        let first = Task { await failure.retry() }
        await gate.waitUntilEntered()
        await failure.retry()
        gate.open()
        await first.value
        #expect(sessions.signInIDs.count == 2 && runtime.stage == .home)
    }

    @Test func aRefreshThatIsCutShortAnswersAtOnce() async {
        let gate = Gate()
        let sessions = FakeSessions()
        sessions.onRestore = { _ in
            await gate.arrive()
            return nil
        }
        let runtime = runtime(FakeLogins(logins: [savedLogin("one")]), sessions)
        let refresh = Task { await runtime.refreshWidget() }
        await gate.waitUntilEntered()
        refresh.cancel()
        await refresh.value
        gate.open()
    }
}
