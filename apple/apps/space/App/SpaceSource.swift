import Foundation

struct SpacePage {
    let posts: [SpacePost]
    let next: String?
}

struct SpaceFriend {
    let person: SpacePerson
    let unread: Bool
    let last: SpaceLast?
}

struct SpacePeople {
    let friends: [SpaceFriend]
    let requests: [SpaceRequest]
    let sent: [SpaceRequest]
}

struct SpaceUpload: Sendable {
    let jpeg: Data
    let width: Int
    let height: Int
    var clip: SpaceClip?
}

struct SpaceThread {
    let messages: [SpaceMessage]
    let earlier: String?
}

@MainActor
protocol SpaceSource: AnyObject {
    func savedPosts() async throws -> [SpacePost]?
    func savedOwnPosts() async throws -> [SpacePost]?
    func savedPeople() async throws -> SpacePeople?
    func feed(after cursor: String?) async throws -> SpacePage
    func ownPosts(after cursor: String?) async throws -> SpacePage
    func people() async throws -> SpacePeople
    func markFeedSeen() async throws
    func post(_ postID: String, by authorID: String) async throws -> SpacePost
    func picture(_ id: String) async throws -> Data
    func saveVideo(_ picture: String, to file: URL) async throws

    func like(_ post: SpacePost, _ liked: Bool) async throws
    func publish(_ photos: [SpaceUpload], _ caption: String, request: String) async throws
        -> SpacePost
    func delete(_ postID: String) async throws
    func comments(on post: SpacePost) async throws -> [SpaceComment]
    func comment(on post: SpacePost, id: String, text: String) async throws
    func deleteComment(_ commentID: String, on postID: String) async throws

    func addFriend(_ username: String) async throws -> FriendState
    func accept(_ requestID: String) async throws
    func removeRequest(_ requestID: String) async throws
    func unfriend(_ friendID: String) async throws
    func poke(_ friendID: String) async throws

    func messages(with friendID: String, before cursor: String?) async throws -> SpaceThread
    func send(_ text: String, to friendID: String, quoting quote: SpaceQuote?) async throws
        -> SpaceMessage
    func love(_ messageID: String, _ loved: Bool) async throws
    func markRead(_ friendID: String) async throws
}
