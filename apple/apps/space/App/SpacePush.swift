import FirebaseCore
import FirebaseMessaging
import Foundation
import Observation
import UIKit
import UserNotifications
import os

struct PushContact: Sendable {
    let id: String
    let name: String?
    let picture: String?
}

@MainActor
@Observable
final class SpacePushController {
    private static let logger = Logger(subsystem: "com.ente.space", category: "push")
    private static let enabledKey = "SpacePushEnabled"
    private static let lastRegisteredAtKey = "SpacePushLastRegisteredAt"
    private static let lastRegisteredTokenDigestKey = "SpacePushLastRegisteredTokenDigest"
    private static let legacyLastRegisteredTokenKey = "SpacePushLastRegisteredToken"
    private static let lastRegisteredLoginKey = "SpacePushLastRegisteredLoginId"
    private static let pendingTokenDeleteKey = "SpacePushPendingTokenDelete"
    private static let reregisterInterval: TimeInterval = 14 * 24 * 60 * 60

    private static let firebaseAppID = "1:817308839677:ios:6eb3d1a4b92a683e185894"
    private static let firebaseAPIKey = "AIzaSyA79mtBDN8Jt42ev-eFyLPQ21HRxASjnsQ"
    private static let firebaseSenderID = "817308839677"
    private static let firebaseProjectID = "ente-photos-d38a3"
    private static let firebaseStorageBucket = "ente-photos-d38a3.firebasestorage.app"
    private static let firebaseBundleID = "com.ente.space"

    private struct Session {
        let login: SpaceLogin
        let loginId: String
        let mySpaceId: String
    }

    private struct ForegroundState {
        var activeChatID: String?
        var activePostID: Int64?
    }

    private(set) var isEnabled = false
    private(set) var needsSettings = false
    private(set) var busy = false

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let store = SpacePushStore.fromBundle()
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var foreground = ForegroundState()
    @ObservationIgnored private var onForegroundEvent: ((SpacePushEvent) -> Void)?
    @ObservationIgnored private var epoch: UInt64 = 0
    @ObservationIgnored private let cacheLock = OSAllocatedUnfairLock(initialState: UInt64(0))
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var firebaseConfigured = false
    @ObservationIgnored private weak var messagingDelegate: MessagingDelegate?
    @ObservationIgnored private var apnsToken: Data?
    @ObservationIgnored private var apnsWaiters: [UUID: CheckedContinuation<Data?, Never>] = [:]
    @ObservationIgnored private var latestContacts: [PushContact] = []
    @ObservationIgnored private var avatarFetcher: (@MainActor (String) async throws -> Data?)?
    @ObservationIgnored private var avatarSyncTask: Task<Void, Never>?
    @ObservationIgnored private var pendingEnableFromSettings = false

    var userEnabled: Bool {
        get { defaults.bool(forKey: Self.enabledKey) }
        set { defaults.set(newValue, forKey: Self.enabledKey) }
    }

    func setMessagingDelegate(_ delegate: MessagingDelegate) {
        messagingDelegate = delegate
        if firebaseConfigured {
            Messaging.messaging().delegate = delegate
        }
    }

    func attach(
        login: SpaceLogin,
        loginId: String,
        mySpaceId: String,
        onForegroundEvent: @escaping (SpacePushEvent) -> Void,
        fetchAvatar: @escaping @MainActor (String) async throws -> Data?
    ) {
        session = Session(login: login, loginId: loginId, mySpaceId: mySpaceId)
        self.onForegroundEvent = onForegroundEvent
        self.avatarFetcher = fetchAvatar
        enqueue { [weak self] in
            guard let self else { return }
            if !self.userEnabled && self.defaults.bool(forKey: Self.pendingTokenDeleteKey) {
                if let active = self.session {
                    try? await active.login.unregisterPushToken()
                }
                let deleted = await self.deleteFCMToken()
                if deleted && !self.userEnabled {
                    self.defaults.removeObject(forKey: Self.pendingTokenDeleteKey)
                }
            }
            await self.refreshPermissionStatus()
            _ = await self.sync(force: false)
        }
    }

    func onForeground() {
        retryPendingTokenDeleteIfNeeded()
        guard session != nil else { return }
        if pendingEnableFromSettings {
            pendingEnableFromSettings = false
            Task { await resumeEnableFromSettings() }
            return
        }
        enqueue { [weak self] in
            guard let self else { return }
            await self.refreshPermissionStatus()
            _ = await self.sync(force: false)
        }
    }

    func onNewFCMToken(_ token: String) {
        guard !token.isEmpty, userEnabled, session != nil else { return }
        enqueue { [weak self] in
            guard let self else { return }
            _ = await self.sync(force: false, providedToken: token)
        }
    }

    func didRegisterForRemoteNotifications(deviceToken: Data) {
        let hadWaiters = !apnsWaiters.isEmpty
        apnsToken = deviceToken
        if firebaseConfigured {
            Messaging.messaging().apnsToken = deviceToken
        }
        resolveApnsWaiters(with: deviceToken)
        if !hadWaiters && userEnabled && session != nil {
            enqueue { [weak self] in
                guard let self else { return }
                _ = await self.sync(force: false)
            }
        }
    }

    func didFailToRegisterForRemoteNotifications(error: Error? = nil) {
        if let error {
            Self.logger.error(
                "APNs registration failed: \(String(describing: error), privacy: .public)")
        } else {
            Self.logger.error("APNs registration failed")
        }
        resolveApnsWaiters(with: nil)
    }

    func retryPendingLogoutCleanup() {
        guard session == nil else { return }
        if userEnabled {
            _ = bumpEpoch()
            userEnabled = false
            clearRegistrationPrefs()
            clearLocalKeyAndNotifications()
            clearCachedContacts(includeNames: true)
        }
        retryPendingTokenDeleteIfNeeded()
    }

    private func retryPendingTokenDeleteIfNeeded() {
        guard !userEnabled, defaults.bool(forKey: Self.pendingTokenDeleteKey) else { return }
        enqueue { [weak self] in
            guard let self, !self.userEnabled,
                self.defaults.bool(forKey: Self.pendingTokenDeleteKey)
            else { return }
            if let active = self.session {
                try? await active.login.unregisterPushToken()
            }
            let deleted = await self.deleteFCMToken()
            if deleted && !self.userEnabled {
                self.defaults.removeObject(forKey: Self.pendingTokenDeleteKey)
            }
        }
    }

    func syncContacts(loginId: String, contacts: [PushContact]) {
        latestContacts = contacts
        guard let store else { return }
        guard userEnabled, session?.loginId == loginId else {
            avatarSyncTask?.cancel()
            avatarSyncTask = nil
            return
        }
        var names: [String: String] = [:]
        for contact in contacts {
            if let name = contact.name, !name.isEmpty {
                names[contact.id] = name
            }
        }
        scheduleAvatarSync(loginId: loginId, contacts: contacts, names: names)
    }

    private func scheduleAvatarSync(
        loginId: String, contacts: [PushContact], names: [String: String]
    ) {
        guard let store, userEnabled, session?.loginId == loginId else { return }
        let startEpoch = epoch
        let fetcher = avatarFetcher
        let lock = cacheLock
        avatarSyncTask?.cancel()
        avatarSyncTask = Task { @MainActor [weak self] in
            let existingAvatarIds = await Task.detached(priority: .utility) {
                store.readContacts(loginId: loginId).avatarIds
            }.value
            var nextAvatarIds: [String: String] = [:]
            var keepFiles: Set<String> = []
            for contact in contacts {
                guard !Task.isCancelled else { return }
                guard let picture = contact.picture, !picture.isEmpty else { continue }
                let fileName = SpacePushStore.avatarFileName(
                    loginId: loginId, actorSpaceId: contact.id)
                let contactID = contact.id
                if existingAvatarIds[contactID] == picture {
                    let exists = await Task.detached(priority: .utility) {
                        store.readAvatar(loginId: loginId, actorSpaceId: contactID) != nil
                    }.value
                    if exists {
                        keepFiles.insert(fileName)
                        nextAvatarIds[contactID] = picture
                        continue
                    }
                }
                guard let fetcher,
                    let data = try? await fetcher(picture),
                    !data.isEmpty,
                    data.count <= SpacePushConstants.maxAvatarBytes
                else { continue }
                guard !Task.isCancelled, let self, self.epoch == startEpoch, self.userEnabled,
                    self.session?.loginId == loginId
                else { return }
                let wrote = await Task.detached(priority: .utility) {
                    lock.withLock { currentEpoch in
                        guard currentEpoch == startEpoch else { return false }
                        return store.writeAvatar(data, loginId: loginId, actorSpaceId: contactID)
                    }
                }.value
                if wrote {
                    keepFiles.insert(fileName)
                    nextAvatarIds[contactID] = picture
                }
            }
            guard !Task.isCancelled, let self, self.epoch == startEpoch, self.userEnabled,
                self.session?.loginId == loginId
            else { return }
            let finalAvatarIds = nextAvatarIds
            let finalKeep = keepFiles
            await Task.detached(priority: .utility) {
                lock.withLock { currentEpoch in
                    guard currentEpoch == startEpoch else { return }
                    store.pruneAvatars(keeping: finalKeep)
                    store.writeContacts(loginId: loginId, names: names, avatarIds: finalAvatarIds)
                }
            }.value
        }
    }

    func setActiveScreen(chatFriendID: String?, postID: Int64?) {
        foreground = ForegroundState(activeChatID: chatFriendID, activePostID: postID)
    }

    func clearDelivered(threadIDs: Set<String>) {
        guard !threadIDs.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { notifications in
            let matching =
                notifications
                .filter { threadIDs.contains($0.request.content.threadIdentifier) }
                .map(\.request.identifier)
            if !matching.isEmpty {
                center.removeDeliveredNotifications(withIdentifiers: matching)
            }
        }
    }

    func refreshPermissionStatus() async {
        guard !busy else { return }
        await applyPermissionStatus()
    }

    private func applyPermissionStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let allowed = Self.isAuthorized(settings.authorizationStatus)
        isEnabled = userEnabled && allowed
        needsSettings = settings.authorizationStatus == .denied || (userEnabled && !allowed)
    }

    private func resumeEnableFromSettings() async {
        guard !busy, session != nil else { return }
        busy = true
        defer { busy = false }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if Self.isAuthorized(settings.authorizationStatus) {
            isEnabled = true
            needsSettings = false
            UIApplication.shared.registerForRemoteNotifications()
            _ = await enable()
        }
        await applyPermissionStatus()
    }

    func toggle(enabled: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        if !enabled {
            isEnabled = false
            needsSettings = false
            await disable()
            await applyPermissionStatus()
            return
        }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            let granted =
                (try? await center.requestAuthorization(options: [.alert, .badge, .sound]))
                ?? false
            if granted {
                isEnabled = true
                needsSettings = false
                UIApplication.shared.registerForRemoteNotifications()
                _ = await enable()
            } else {
                needsSettings = true
                isEnabled = false
            }
        case .authorized, .provisional, .ephemeral:
            isEnabled = true
            needsSettings = false
            UIApplication.shared.registerForRemoteNotifications()
            _ = await enable()
        case .denied:
            openSystemSettings()
        @unknown default:
            openSystemSettings()
        }
        await applyPermissionStatus()
    }

    func enable() async -> Bool {
        guard let active = session else { return false }
        let startEpoch = epoch
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard epoch == startEpoch, session?.login === active.login,
            Self.isAuthorized(settings.authorizationStatus)
        else { return false }
        userEnabled = true
        let ok = await enqueueResult { [weak self] in
            guard let self else { return false }
            return await self.sync(force: true, expectedLogin: active.login)
        }
        if ok, !latestContacts.isEmpty {
            syncContacts(loginId: active.loginId, contacts: latestContacts)
        }
        return ok
    }

    func disable() async {
        let targetEpoch = bumpEpoch()
        let active = session
        avatarSyncTask?.cancel()
        avatarSyncTask = nil
        pendingEnableFromSettings = false
        userEnabled = false
        defaults.set(true, forKey: Self.pendingTokenDeleteKey)
        UIApplication.shared.unregisterForRemoteNotifications()
        apnsToken = nil
        resolveApnsWaiters(with: nil)
        clearRegistrationPrefs()
        clearLocalKeyAndNotifications()
        clearCachedContacts(includeNames: true)
        await enqueueResult { [weak self] in
            guard let self, self.epoch == targetEpoch else { return }
            if let active {
                try? await active.login.unregisterPushToken()
            }
            let deleted = await self.deleteFCMToken()
            if deleted && self.epoch == targetEpoch {
                self.defaults.removeObject(forKey: Self.pendingTokenDeleteKey)
            }
        }
    }

    func onSignOut(previous: SpaceLogin?) {
        session = nil
        onForegroundEvent = nil
        avatarFetcher = nil
        latestContacts = []
        avatarSyncTask?.cancel()
        avatarSyncTask = nil
        pendingEnableFromSettings = false
        _ = bumpEpoch()
        UIApplication.shared.unregisterForRemoteNotifications()
        apnsToken = nil
        resolveApnsWaiters(with: nil)
        clearLocalKeyAndNotifications()
        clearCachedContacts(includeNames: true)
        userEnabled = false
        defaults.set(true, forKey: Self.pendingTokenDeleteKey)
        clearRegistrationPrefs()
        enqueue { [weak self] in
            guard let self else { return }
            if let previous {
                try? await previous.unregisterPushToken()
            }
            let deleted = await self.deleteFCMToken()
            if deleted && !self.userEnabled {
                self.defaults.removeObject(forKey: Self.pendingTokenDeleteKey)
            }
        }
    }

    func handleForegroundNotification(ciphertextB64: String?) -> UNNotificationPresentationOptions {
        guard let ciphertextB64, let event = decryptEvent(ciphertextB64: ciphertextB64) else {
            return [.banner, .list, .sound]
        }
        onForegroundEvent?(event)
        let chatMatch =
            foreground.activeChatID != nil
            && foreground.activeChatID == event.actorSpaceId
            && event.isChatForegroundKind
        let postMatch =
            foreground.activePostID != nil
            && foreground.activePostID == event.postId
            && event.isPostForegroundKind
        if chatMatch || postMatch {
            return []
        }
        return [.banner, .list, .sound]
    }

    func handleNotificationTap(ciphertextB64: String?) -> SpacePushTap? {
        guard let ciphertextB64 else { return .home }
        guard let store, case .found(let key) = store.readKey(),
            let ciphertext = decodePushCiphertext(ciphertextB64),
            let plaintext = try? decryptSpaceNotification(
                ciphertext: ciphertext, privateKey: key.privateKey),
            let event = SpacePushEvent.parse(plaintext)
        else { return .home }
        let names = store.readNames(loginId: key.loginId)
        return event.tap(actorName: event.displayActor(names: names))
    }

    private func decryptEvent(ciphertextB64: String) -> SpacePushEvent? {
        guard let store, case .found(let key) = store.readKey(),
            let ciphertext = decodePushCiphertext(ciphertextB64),
            let plaintext = try? decryptSpaceNotification(
                ciphertext: ciphertext, privateKey: key.privateKey)
        else { return nil }
        return SpacePushEvent.parse(plaintext)
    }

    private func sync(
        force: Bool,
        providedToken: String? = nil,
        expectedLogin: SpaceLogin? = nil
    ) async -> Bool {
        guard let active = session else { return false }
        if let expectedLogin, active.login !== expectedLogin { return false }
        let startEpoch = epoch
        guard userEnabled else { return false }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard epoch == startEpoch, userEnabled, session?.login === active.login else {
            return false
        }
        guard Self.isAuthorized(settings.authorizationStatus) else {
            if firebaseConfigured {
                Messaging.messaging().isAutoInitEnabled = false
            }
            if hasStoredRegistration {
                try? await active.login.unregisterPushToken()
                if epoch == startEpoch {
                    clearRegistrationPrefs()
                }
            }
            return false
        }
        guard let ensured = ensureKey(for: active, startEpoch: startEpoch) else { return false }
        guard let token = await resolveFCMToken(providedToken: providedToken), !token.isEmpty else {
            return false
        }
        guard epoch == startEpoch, userEnabled, session?.login === active.login else {
            return false
        }
        let tokenDigest = SpacePushStore.tokenDigest(token)
        guard
            needsRegistration(
                loginId: active.loginId, tokenDigest: tokenDigest,
                force: force || ensured.created)
        else {
            return true
        }
        do {
            try await active.login.registerPushToken(
                fcmToken: token, platform: .ios, publicKey: ensured.key.publicKey)
        } catch {
            Self.logger.error(
                "Failed to register push token: \(String(describing: error), privacy: .public)")
            return false
        }
        if epoch == startEpoch && userEnabled {
            defaults.set(Date.now.timeIntervalSince1970, forKey: Self.lastRegisteredAtKey)
            defaults.set(tokenDigest, forKey: Self.lastRegisteredTokenDigestKey)
            defaults.removeObject(forKey: Self.legacyLastRegisteredTokenKey)
            defaults.set(active.loginId, forKey: Self.lastRegisteredLoginKey)
            defaults.removeObject(forKey: Self.pendingTokenDeleteKey)
        }
        return true
    }

    private var hasStoredRegistration: Bool {
        defaults.double(forKey: Self.lastRegisteredAtKey) > 0
            || defaults.string(forKey: Self.lastRegisteredLoginKey) != nil
    }

    private func needsRegistration(loginId: String, tokenDigest: String, force: Bool) -> Bool {
        if force { return true }
        let lastTokenDigest = defaults.string(forKey: Self.lastRegisteredTokenDigestKey)
        let lastLogin = defaults.string(forKey: Self.lastRegisteredLoginKey)
        let lastAt = defaults.double(forKey: Self.lastRegisteredAtKey)
        return lastTokenDigest != tokenDigest || lastLogin != loginId
            || Date.now.timeIntervalSince1970 - lastAt >= Self.reregisterInterval
    }

    private func ensureKey(for active: Session, startEpoch: UInt64) -> (
        key: StoredPushKey, created: Bool
    )? {
        guard let store, epoch == startEpoch, userEnabled, session?.login === active.login else {
            return nil
        }
        switch store.readKey() {
        case .locked:
            return nil
        case .found(let existing) where existing.loginId == active.loginId:
            return (existing, false)
        case .found, .absent:
            break
        }
        let pair = generatePushKey()
        guard epoch == startEpoch, userEnabled, session?.login === active.login else {
            return nil
        }
        let key = StoredPushKey(
            loginId: active.loginId,
            mySpaceId: active.mySpaceId,
            privateKey: pair.privateKey,
            publicKey: pair.publicKey)
        do {
            try store.writeKey(key)
            clearRegistrationPrefs()
            return (key, true)
        } catch {
            Self.logger.error(
                "Failed to store push key: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private func ensureFirebaseConfigured(autoInit: Bool) {
        if !firebaseConfigured {
            if FirebaseApp.app() == nil {
                let options = FirebaseOptions(
                    googleAppID: Self.firebaseAppID, gcmSenderID: Self.firebaseSenderID)
                options.apiKey = Self.firebaseAPIKey
                options.projectID = Self.firebaseProjectID
                options.storageBucket = Self.firebaseStorageBucket
                options.bundleID = Self.firebaseBundleID
                FirebaseApp.configure(options: options)
            }
            if let messagingDelegate {
                Messaging.messaging().delegate = messagingDelegate
            }
            firebaseConfigured = true
        }
        if let apnsToken {
            Messaging.messaging().apnsToken = apnsToken
        }
        Messaging.messaging().isAutoInitEnabled = autoInit
    }

    private func resolveFCMToken(providedToken: String?) async -> String? {
        if let providedToken, !providedToken.isEmpty {
            ensureFirebaseConfigured(autoInit: true)
            return providedToken
        }
        guard let apnsToken = await awaitApnsToken(timeoutSeconds: 15) else {
            Self.logger.error("Timed out waiting for APNs token")
            return nil
        }
        ensureFirebaseConfigured(autoInit: true)
        Messaging.messaging().apnsToken = apnsToken
        for attempt in 1...2 {
            do {
                return try await Messaging.messaging().token()
            } catch {
                Self.logger.error(
                    "FCM token fetch attempt \(attempt) failed: \(String(describing: error), privacy: .public)"
                )
                if attempt == 1 {
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
        return nil
    }

    private func deleteFCMToken() async -> Bool {
        ensureFirebaseConfigured(autoInit: false)
        do {
            try await Messaging.messaging().deleteToken()
            return true
        } catch {
            return false
        }
    }

    private func awaitApnsToken(timeoutSeconds: Double) async -> Data? {
        if let apnsToken { return apnsToken }
        UIApplication.shared.registerForRemoteNotifications()
        let waiterID = UUID()
        return await withCheckedContinuation { continuation in
            apnsWaiters[waiterID] = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard let self, let pending = self.apnsWaiters.removeValue(forKey: waiterID) else {
                    return
                }
                pending.resume(returning: nil)
            }
        }
    }

    private func resolveApnsWaiters(with token: Data?) {
        let pending = apnsWaiters
        apnsWaiters.removeAll()
        for continuation in pending.values {
            continuation.resume(returning: token)
        }
    }

    private func bumpEpoch() -> UInt64 {
        epoch &+= 1
        let next = epoch
        cacheLock.withLock { $0 = next }
        return next
    }

    private func clearCachedContacts(includeNames: Bool) {
        guard let store else { return }
        cacheLock.withLock { _ in
            store.clearAvatars()
            if includeNames {
                store.clearNames()
            }
        }
    }

    private func clearLocalKeyAndNotifications() {
        store?.clearKey()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    private func clearRegistrationPrefs() {
        defaults.removeObject(forKey: Self.lastRegisteredAtKey)
        defaults.removeObject(forKey: Self.lastRegisteredTokenDigestKey)
        defaults.removeObject(forKey: Self.legacyLastRegisteredTokenKey)
        defaults.removeObject(forKey: Self.lastRegisteredLoginKey)
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        pendingEnableFromSettings = true
        UIApplication.shared.open(url)
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            await work()
        }
    }

    private func enqueueResult<T: Sendable>(
        _ work: @escaping @MainActor () async -> T
    ) async -> T {
        let previous = tail
        let task = Task { @MainActor () -> T in
            await previous?.value
            return await work()
        }
        tail = Task { @MainActor in
            _ = await task.value
        }
        return await task.value
    }

    private static func isAuthorized(_ status: UNAuthorizationStatus) -> Bool {
        status == .authorized || status == .provisional || status == .ephemeral
    }
}

final class SpaceAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate,
    MessagingDelegate
{
    private var push: SpacePushController?
    private var onTap: ((SpacePushTap) -> Void)?
    private var pendingApnsToken: Data?
    private var pendingApnsFailure = false
    private var pendingFCMToken: String?
    private var hasPendingTap = false
    private var pendingTapCiphertext: String?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func bind(push: SpacePushController, onTap: @escaping (SpacePushTap) -> Void) {
        self.push = push
        self.onTap = onTap
        push.setMessagingDelegate(self)
        if let token = pendingApnsToken {
            pendingApnsToken = nil
            push.didRegisterForRemoteNotifications(deviceToken: token)
        } else if pendingApnsFailure {
            pendingApnsFailure = false
            push.didFailToRegisterForRemoteNotifications()
        }
        if let fcmToken = pendingFCMToken {
            pendingFCMToken = nil
            push.onNewFCMToken(fcmToken)
        }
        if hasPendingTap {
            let ciphertext = pendingTapCiphertext
            hasPendingTap = false
            pendingTapCiphertext = nil
            if let tap = push.handleNotificationTap(ciphertextB64: ciphertext) {
                onTap(tap)
            }
        }
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        if let push {
            push.didRegisterForRemoteNotifications(deviceToken: deviceToken)
        } else {
            pendingApnsToken = deviceToken
            pendingApnsFailure = false
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        if let push {
            push.didFailToRegisterForRemoteNotifications(error: error)
        } else {
            pendingApnsFailure = true
        }
    }

    nonisolated func messaging(
        _ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?
    ) {
        guard let fcmToken, !fcmToken.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let push = self.push {
                push.onNewFCMToken(fcmToken)
            } else {
                self.pendingFCMToken = fcmToken
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler:
            @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let ciphertext =
            notification.request.content.userInfo[SpacePushConstants.ciphertextField]
            as? String
        if Thread.isMainThread {
            let options = MainActor.assumeIsolated {
                self.push?.handleForegroundNotification(ciphertextB64: ciphertext) ?? [
                    .banner, .list, .sound,
                ]
            }
            completionHandler(options)
        } else {
            nonisolated(unsafe) let finish = completionHandler
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    let options =
                        self?.push?.handleForegroundNotification(ciphertextB64: ciphertext) ?? [
                            .banner, .list, .sound,
                        ]
                    finish(options)
                }
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let ciphertext =
            response.notification.request.content.userInfo[
                SpacePushConstants.ciphertextField
            ] as? String
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.deliverTap(ciphertext: ciphertext)
            }
            completionHandler()
        } else {
            nonisolated(unsafe) let finish = completionHandler
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.deliverTap(ciphertext: ciphertext)
                    finish()
                }
            }
        }
    }

    private func deliverTap(ciphertext: String?) {
        if let push, let onTap {
            if let tap = push.handleNotificationTap(ciphertextB64: ciphertext) {
                onTap(tap)
            }
        } else {
            hasPendingTap = true
            pendingTapCiphertext = ciphertext
        }
    }
}
