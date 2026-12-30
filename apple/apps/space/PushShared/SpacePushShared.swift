import CryptoKit
import EnteKeychain
import Foundation
import Security

enum SpacePushConstants {
    static let ciphertextField = "notificationCiphertext"
    static let title = "Ente Space"
    static let genericBody = "New activity"
    static let someone = "Someone"
    static let supportedPayloadVersion = 1
    static let pushActiveDefaultsKey = "SpacePushActive"
    static let keychainService = "com.ente.space.push"
    static let keyAccount = "key"
    static let namesAccount = "names"
    static let avatarsDirectoryName = "push-avatars"
    static let maxAvatarBytes = 65_536
    static let minCiphertextBytes = 1137
    static let maxCiphertextBytes = 4096
    static let privateKeyBytes = 32
    static let publicKeyBytes = 1216

    static let kindPostCreated = "post_created"
    static let kindPostLiked = "post_liked"
    static let kindComment = "comment"
    static let kindCommentReply = "comment_reply"
    static let kindCommentReaction = "comment_reaction"
    static let kindMessageSent = "message_sent"
    static let kindPostReplied = "post_replied"
    static let kindMessageLiked = "message_liked"
    static let kindPokeSent = "poke_sent"
    static let kindFriendRequested = "friend_requested"
    static let kindFriendAdded = "friend_added"

    static let chatForegroundKinds: Set<String> = [
        kindMessageSent,
        kindPostReplied,
        kindMessageLiked,
    ]
    static let postForegroundKinds: Set<String> = [
        kindPostLiked,
        kindComment,
        kindCommentReply,
        kindCommentReaction,
    ]
}

struct StoredPushKey: Codable, Sendable {
    let loginId: String
    let mySpaceId: String
    let privateKey: Data
    let publicKey: Data

    var isValid: Bool {
        !loginId.isEmpty && privateKey.count == SpacePushConstants.privateKeyBytes
            && publicKey.count == SpacePushConstants.publicKeyBytes
    }
}

struct StoredPushNames: Codable, Sendable {
    let loginId: String
    let names: [String: String]
    let avatarIds: [String: String]?

    init(loginId: String, names: [String: String], avatarIds: [String: String]? = nil) {
        self.loginId = loginId
        self.names = names
        self.avatarIds = avatarIds
    }
}

enum SpacePushKeyLookup: Sendable {
    case found(StoredPushKey)
    case absent
    case locked
}

struct SpacePushStore: Sendable {
    let keychainGroup: String
    let appGroup: String

    static func fromBundle(_ bundle: Bundle = .main) -> Self? {
        guard let info = bundle.infoDictionary,
            let keychainGroup = info["PushKeychainGroup"] as? String,
            let appGroup = info["AccountAppGroup"] as? String,
            !keychainGroup.isEmpty, !appGroup.isEmpty
        else { return nil }
        return Self(keychainGroup: keychainGroup, appGroup: appGroup)
    }

    private var keyItem: KeychainItem {
        Keychain(group: keychainGroup, access: .afterFirstUnlock)
            .item(service: SpacePushConstants.keychainService, key: SpacePushConstants.keyAccount)
    }

    private var namesItem: KeychainItem {
        Keychain(group: keychainGroup, access: .afterFirstUnlock)
            .item(
                service: SpacePushConstants.keychainService, key: SpacePushConstants.namesAccount)
    }

    private var defaults: UserDefaults? {
        UserDefaults(suiteName: appGroup)
    }

    var isActive: Bool {
        defaults?.bool(forKey: SpacePushConstants.pushActiveDefaultsKey) == true
    }

    func setActive(_ active: Bool) {
        defaults?.set(active, forKey: SpacePushConstants.pushActiveDefaultsKey)
    }

    func readKey() -> SpacePushKeyLookup {
        guard isActive else { return .absent }
        do {
            guard let data = try keyItem.read() else { return .absent }
            let key = try JSONDecoder().decode(StoredPushKey.self, from: data)
            return key.isValid ? .found(key) : .absent
        } catch KeychainError.status(errSecInteractionNotAllowed) {
            return .locked
        } catch {
            return .absent
        }
    }

    func writeKey(_ key: StoredPushKey) throws {
        guard key.isValid else { throw KeychainError.invalidData }
        let data = try JSONEncoder().encode(key)
        try keyItem.write(data)
        setActive(true)
    }

    func clearKey() {
        setActive(false)
        try? keyItem.remove()
    }

    static func tokenDigest(_ token: String) -> String {
        let digest = SHA256.hash(data: Data(token.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func avatarFileName(loginId: String, actorSpaceId: String) -> String {
        let digest = SHA256.hash(data: Data("\(loginId):\(actorSpaceId)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined() + ".jpg"
    }

    private var avatarsDirectory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appending(path: SpacePushConstants.avatarsDirectoryName, directoryHint: .isDirectory)
    }

    func readContacts(loginId: String) -> (names: [String: String], avatarIds: [String: String]) {
        guard let data = try? namesItem.read(),
            let record = try? JSONDecoder().decode(StoredPushNames.self, from: data),
            record.loginId == loginId
        else { return ([:], [:]) }
        return (record.names, record.avatarIds ?? [:])
    }

    func readNames(loginId: String) -> [String: String] {
        readContacts(loginId: loginId).names
    }

    func writeContacts(loginId: String, names: [String: String], avatarIds: [String: String]) {
        let record = StoredPushNames(loginId: loginId, names: names, avatarIds: avatarIds)
        guard let data = try? JSONEncoder().encode(record) else { return }
        try? namesItem.write(data)
    }

    func clearNames() {
        try? namesItem.remove()
    }

    func readAvatar(loginId: String, actorSpaceId: String) -> Data? {
        guard isActive,
            let url = avatarsDirectory?.appending(
                path: Self.avatarFileName(loginId: loginId, actorSpaceId: actorSpaceId)),
            let data = try? Data(contentsOf: url),
            !data.isEmpty, data.count <= SpacePushConstants.maxAvatarBytes
        else { return nil }
        return data
    }

    @discardableResult
    func writeAvatar(_ data: Data, loginId: String, actorSpaceId: String) -> Bool {
        guard !data.isEmpty, data.count <= SpacePushConstants.maxAvatarBytes,
            var directory = avatarsDirectory
        else { return false }
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            let url = directory.appending(
                path: Self.avatarFileName(loginId: loginId, actorSpaceId: actorSpaceId))
            try data.write(
                to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
        }
    }

    func pruneAvatars(keeping fileNames: Set<String>) {
        guard let directory = avatarsDirectory,
            let entries = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)
        else { return }
        for entry in entries where !fileNames.contains(entry.lastPathComponent) {
            try? FileManager.default.removeItem(at: entry)
        }
    }

    func clearAvatars() {
        guard let directory = avatarsDirectory else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}

struct SpacePushEvent: Sendable, Equatable {
    let kind: String
    let actorSpaceId: String
    let actorSlug: String
    let postSpaceId: String?
    let postId: Int64?
    let commentId: String?

    private struct RawPayload: Decodable {
        let v: Int?
        let kind: String?
        let actorSpaceId: String?
        let actorSlug: String?
        let postSpaceId: String?
        let postId: Int64?
        let commentId: String?
    }

    static func parse(_ plaintext: Data) -> Self? {
        guard let raw = try? JSONDecoder().decode(RawPayload.self, from: plaintext),
            raw.v == SpacePushConstants.supportedPayloadVersion,
            let kind = raw.kind, !kind.isEmpty,
            let actorSpaceId = raw.actorSpaceId, !actorSpaceId.isEmpty
        else { return nil }
        let postSpaceId = raw.postSpaceId.flatMap { $0.isEmpty ? nil : $0 }
        let postId = raw.postId.flatMap { $0 > 0 ? $0 : nil }
        let commentId = raw.commentId.flatMap { $0.isEmpty ? nil : $0 }
        return Self(
            kind: kind,
            actorSpaceId: actorSpaceId,
            actorSlug: raw.actorSlug ?? "",
            postSpaceId: postSpaceId,
            postId: postId,
            commentId: commentId)
    }

    var isChatForegroundKind: Bool {
        SpacePushConstants.chatForegroundKinds.contains(kind)
    }

    var isPostForegroundKind: Bool {
        SpacePushConstants.postForegroundKinds.contains(kind)
    }

    func displayActor(names: [String: String]) -> String {
        if let name = names[actorSpaceId], !name.isEmpty { return name }
        if !actorSlug.isEmpty { return "@\(actorSlug)" }
        return SpacePushConstants.someone
    }

    func notificationBody(mySpaceId: String, actorName: String) -> String {
        switch kind {
        case SpacePushConstants.kindPostCreated:
            "\(actorName) shared a new post"
        case SpacePushConstants.kindPostLiked:
            "\(actorName) liked your post"
        case SpacePushConstants.kindComment:
            postSpaceId == mySpaceId
                ? "\(actorName) commented on your post"
                : "\(actorName) commented on a post"
        case SpacePushConstants.kindCommentReply:
            "\(actorName) replied to your comment"
        case SpacePushConstants.kindCommentReaction:
            "\(actorName) reacted to your comment"
        case SpacePushConstants.kindMessageSent:
            "\(actorName) sent you a message"
        case SpacePushConstants.kindPostReplied:
            "\(actorName) replied to your post"
        case SpacePushConstants.kindMessageLiked:
            "\(actorName) reacted to your message"
        case SpacePushConstants.kindPokeSent:
            "\(actorName) poked you"
        case SpacePushConstants.kindFriendRequested:
            "\(actorName) wants to be friends"
        case SpacePushConstants.kindFriendAdded:
            "\(actorName) accepted your friend request"
        default:
            SpacePushConstants.genericBody
        }
    }

    func communicationBody(mySpaceId: String) -> String {
        switch kind {
        case SpacePushConstants.kindPostCreated:
            "Shared a new post"
        case SpacePushConstants.kindPostLiked:
            "Liked your post"
        case SpacePushConstants.kindComment:
            postSpaceId == mySpaceId ? "Commented on your post" : "Commented on a post"
        case SpacePushConstants.kindCommentReply:
            "Replied to your comment"
        case SpacePushConstants.kindCommentReaction:
            "Reacted to your comment"
        case SpacePushConstants.kindMessageSent:
            "Sent you a message"
        case SpacePushConstants.kindPostReplied:
            "Replied to your post"
        case SpacePushConstants.kindMessageLiked:
            "Reacted to your message"
        case SpacePushConstants.kindPokeSent:
            "Poked you"
        case SpacePushConstants.kindFriendRequested:
            "Wants to be friends"
        case SpacePushConstants.kindFriendAdded:
            "Accepted your friend request"
        default:
            SpacePushConstants.genericBody
        }
    }

    func tap(actorName: String) -> SpacePushTap {
        switch kind {
        case SpacePushConstants.kindPostCreated,
            SpacePushConstants.kindPostLiked,
            SpacePushConstants.kindComment,
            SpacePushConstants.kindCommentReply,
            SpacePushConstants.kindCommentReaction:
            if let postSpaceId, let postId {
                return .post(authorID: postSpaceId, postID: postId)
            }
            return .home
        case SpacePushConstants.kindMessageSent,
            SpacePushConstants.kindPostReplied,
            SpacePushConstants.kindMessageLiked,
            SpacePushConstants.kindFriendAdded:
            return .chat(friendID: actorSpaceId)
        case SpacePushConstants.kindPokeSent:
            return .poke(actorID: actorSpaceId, actorName: actorName)
        case SpacePushConstants.kindFriendRequested:
            return .friends
        default:
            return .home
        }
    }

    var threadIdentifier: String {
        switch tap(actorName: SpacePushConstants.someone) {
        case .post(_, let postID): "post:\(postID)"
        case .chat(let friendID): "chat:\(friendID)"
        case .poke(let actorID, _): "poke:\(actorID)"
        case .friends: "friends"
        case .home: "home"
        }
    }
}

enum SpacePushTap: Equatable, Sendable {
    case post(authorID: String, postID: Int64)
    case chat(friendID: String)
    case poke(actorID: String, actorName: String)
    case friends
    case home
}

func decodePushCiphertext(_ ciphertextB64: String) -> Data? {
    guard ciphertextB64.utf8.count <= SpacePushConstants.maxCiphertextBytes,
        let data = Data(base64Encoded: ciphertextB64, options: .ignoreUnknownCharacters),
        data.count >= SpacePushConstants.minCiphertextBytes,
        data.count <= SpacePushConstants.maxCiphertextBytes
    else { return nil }
    return data
}
