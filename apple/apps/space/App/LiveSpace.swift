import Foundation

@MainActor
final class LiveSpace: SpaceSource {
    private let runtime: SpaceRuntime
    private let login: SpaceLogin

    init(runtime: SpaceRuntime, login: SpaceLogin) {
        self.runtime = runtime
        self.login = login
    }

    func savedPosts() async throws -> [SpacePost]? {
        try await call { login in await Task.detached { login.cachedFeed() }.value }?
            .map(SpacePost.init)
    }

    func savedOwnPosts() async throws -> [SpacePost]? {
        try await call { login in await Task.detached { login.cachedOwnPosts() }.value }?
            .map(SpacePost.init)
    }

    func savedPeople() async throws -> SpacePeople? {
        try await call { login in await Task.detached { login.cachedPeople() }.value }
            .map(SpacePeople.init)
    }

    func feed(after cursor: String?) async throws -> SpacePage {
        SpacePage(try await call { try await $0.feed(cursor: cursor) })
    }

    func ownPosts(after cursor: String?) async throws -> SpacePage {
        SpacePage(try await call { try await $0.ownPosts(cursor: cursor) })
    }

    func people() async throws -> SpacePeople {
        SpacePeople(try await call { try await $0.people() })
    }

    func markFeedSeen() async throws {
        try await call { login in await Task.detached { login.markFeedSeen() }.value }
    }

    func post(_ postID: String, by authorID: String) async throws -> SpacePost {
        let id = try number(postID)
        return SpacePost(try await call { try await $0.post(author: authorID, post: id) })
    }

    func picture(_ id: String) async throws -> Data {
        try await call { try await $0.picture(id: id) }
    }

    func saveVideo(_ picture: String, to file: URL) async throws {
        try await call { try await $0.saveVideo(picture: picture, path: file.path) }
    }

    func like(_ post: SpacePost, _ liked: Bool) async throws {
        let id = try number(post.id)
        _ = try await call { try await $0.like(author: post.author.id, post: id, like: liked) }
    }

    func publish(
        _ photos: [SpaceUpload], _ caption: String, request: String
    ) async throws -> SpacePost {
        let photos = photos.map {
            NewPhoto(
                bytes: $0.jpeg, width: Int32($0.width), height: Int32($0.height),
                video: $0.clip.map {
                    NewVideo(path: $0.file.path, durationMs: $0.milliseconds)
                })
        }
        return SpacePost(
            try await call {
                try await $0.publish(photos: photos, caption: caption, request: request)
            })
    }

    func delete(_ postID: String) async throws {
        let id = try number(postID)
        try await call { try await $0.deletePost(post: id) }
    }

    func comments(on post: SpacePost) async throws -> [SpaceComment] {
        let id = try number(post.id)
        return try await call { try await $0.comments(author: post.author.id, post: id) }
            .map(SpaceComment.init)
    }

    func comment(on post: SpacePost, id: String, text: String) async throws {
        let postID = try number(post.id)
        try await call {
            try await $0.addComment(author: post.author.id, post: postID, id: id, text: text)
        }
    }

    func deleteComment(_ commentID: String, on postID: String) async throws {
        let id = try number(postID)
        try await call { try await $0.deleteComment(post: id, comment: commentID) }
    }

    func addFriend(_ username: String) async throws -> FriendState {
        try await call { try await $0.addFriend(username: username) }
    }

    func accept(_ requestID: String) async throws {
        let id = try number(requestID)
        try await call { try await $0.acceptRequest(request: id) }
    }

    func removeRequest(_ requestID: String) async throws {
        let id = try number(requestID)
        try await call { try await $0.removeRequest(request: id) }
    }

    func unfriend(_ friendID: String) async throws {
        try await call { try await $0.unfriend(friend: friendID) }
    }

    func poke(_ friendID: String) async throws {
        try await call { try await $0.poke(friend: friendID) }
    }

    func messages(with friendID: String, before cursor: String?) async throws -> SpaceThread {
        let thread = try await call { try await $0.messages(friend: friendID, before: cursor) }
        return SpaceThread(
            messages: thread.messages.map(SpaceMessage.init), earlier: thread.earlier)
    }

    func send(
        _ text: String, to friendID: String, quoting quote: SpaceQuote?
    ) async throws -> SpaceMessage {
        guard let quote else {
            return SpaceMessage(
                try await call { try await $0.sendMessage(friend: friendID, text: text) })
        }
        let post = try number(quote.postID)
        return SpaceMessage(
            try await call {
                try await $0.replyToPost(
                    author: friendID, post: post, picture: quote.picture, text: text)
            })
    }

    func love(_ messageID: String, _ loved: Bool) async throws {
        try await call { try await $0.love(message: messageID, love: loved) }
    }

    func markRead(_ friendID: String) async throws {
        try await call { try await $0.markRead(friend: friendID) }
    }

    private func call<T>(_ work: (SpaceLogin) async throws -> T) async throws -> T {
        try await runtime.call(login, work)
    }

    private func number(_ id: String) throws -> Int64 {
        guard let number = Int64(id) else { throw SpaceError.Invalid }
        return number
    }
}

extension SpacePerson {
    init(_ person: Person) {
        self.init(
            id: person.id, name: person.name ?? "@\(person.username)", username: person.username,
            avatar: person.picture ?? "")
    }

}

extension SpacePage {
    init(_ feed: Feed) {
        self.init(posts: feed.posts.map(SpacePost.init), next: feed.next)
    }
}

extension SpacePost {
    init(_ post: Post) {
        self.init(
            id: String(post.id), author: SpacePerson(post.author),
            images: post.photos.map(\.picture),
            aspects: post.photos.map(\.aspect), thumbHashes: post.photos.map(\.thumbHash),
            caption: post.caption ?? "",
            createdAt: Date(milliseconds: post.createdAtMs), liked: post.liked,
            likes: Int(post.likes), comments: Int(post.comments), isNew: post.fresh,
            videos: Set(post.photos.filter(\.video).map(\.picture)), unavailable: !post.readable)
    }
}

extension SpaceComment {
    init(_ comment: Comment) {
        self.init(
            id: comment.id, author: SpacePerson(comment.author), text: comment.text,
            canDelete: comment.canDelete)
    }
}

extension SpaceMessage {
    init(_ message: Message) {
        self.init(
            id: message.id, mine: message.mine, text: message.text,
            quote: message.quote.map {
                SpaceQuote(postID: String($0.post), index: 0, picture: $0.picture)
            }, loved: message.loved)
    }
}

extension SpacePeople {
    init(_ people: People) {
        self.init(
            friends: people.friends.map { friend in
                SpaceFriend(
                    person: SpacePerson(friend.person), unread: friend.unread,
                    last: friend.last.flatMap { last in
                        last.text.map {
                            SpaceLast(text: $0, mine: last.mine, isHeart: last.heart)
                        }
                    })
            },
            requests: people.requests.map(SpaceRequest.init),
            sent: people.sent.map(SpaceRequest.init))
    }
}

extension SpaceRequest {
    init(_ request: FriendRequest) {
        self.init(id: String(request.id), person: SpacePerson(request.person))
    }
}

extension Photo {
    fileprivate var aspect: CGFloat? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return CGFloat(width) / CGFloat(height)
    }
}

extension Date {
    fileprivate init(milliseconds: Int64) {
        self.init(timeIntervalSince1970: Double(milliseconds) / 1000)
    }
}
