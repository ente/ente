import EnteWidgets
import Foundation
import Testing

@testable import Space

@MainActor
final class FakeSpace: SpaceSource {
    static let noor = SpacePerson(id: "noor", name: "Noor", username: "noorplants", avatar: "")
    static let mira = SpacePerson(id: "mira", name: "Mira", username: "mirawalks", avatar: "")
    static let sol = SpacePerson(id: "sol", name: "@solbysea", username: "solbysea", avatar: "")
    static let rafi = SpacePerson(id: "rafi", name: "Rafi", username: "rafifilm", avatar: "")

    var pages = [SpacePage(posts: [post(3), post(2), post(1, by: noor)], next: nil)]
    var circle = SpacePeople(
        friends: [SpaceFriend(person: mira, unread: true, last: nil)],
        requests: [SpaceRequest(id: "7", person: sol)], sent: [])
    var discussion: [SpaceComment] = []
    var thread: [SpaceMessage] = []
    var olderThreads: [SpaceThread] = []
    var olderPosts: [SpacePost] = []
    var ownPages = [SpacePage(posts: [post(1, by: noor), post(0, by: noor)], next: nil)]
    var saved: [SpacePost]?
    var savedOwn: [SpacePost]?
    var savedCircle: SpacePeople?
    var isOffline = false
    var failsAfterAccepting = false
    var failsPictures = false
    var refusal: SpaceError?
    var beforeFeedAnswers: (() async -> Void)?
    var beforeOwnAnswers: (() async -> Void)?
    var beforePostAnswers: (() async -> Void)?
    var beforeSavedPostsAnswers: (() async -> Void)?
    var onLike: ((SpacePost, Bool) async throws -> Void)?
    var onPicture: ((String) async throws -> Data)?
    var video: URL?
    private(set) var liked: [Bool] = []
    private(set) var timesSeen = 0
    private(set) var postsAsked = 0
    private(set) var publishRequests: [String] = []
    private(set) var publishedClips: [SpaceClip?] = []
    private var published: [String: SpacePost] = [:]

    static func post(
        _ id: Int, by author: SpacePerson = mira, caption: String = "", images: Int = 1
    ) -> SpacePost {
        SpacePost(
            id: String(id), author: author, images: (0..<images).map { "photo/\(id)/\($0)" },
            caption: caption, createdAt: Date(timeIntervalSince1970: Double(id)), liked: false,
            likes: 0, comments: 0, isNew: false, unavailable: false)
    }

    private func reach() throws { if isOffline { throw SpaceError.Network } }

    private func answer() throws { if failsAfterAccepting { throw SpaceError.Failed } }

    func savedPosts() async -> [SpacePost]? {
        await beforeSavedPostsAnswers?()
        return saved
    }
    func savedOwnPosts() -> [SpacePost]? { savedOwn }
    func savedPeople() -> SpacePeople? { savedCircle }

    func feed(after cursor: String?) async throws -> SpacePage {
        try reach()
        let page = pages[cursor.flatMap(Int.init) ?? 0]
        await beforeFeedAnswers?()
        return page
    }

    func ownPosts(after cursor: String?) async throws -> SpacePage {
        try reach()
        let page = ownPages[cursor.flatMap(Int.init) ?? 0]
        await beforeOwnAnswers?()
        return page
    }

    func people() throws -> SpacePeople {
        try reach()
        return circle
    }

    func markFeedSeen() { timesSeen += 1 }

    func post(_ postID: String, by authorID: String) async throws -> SpacePost {
        postsAsked += 1
        try reach()
        await beforePostAnswers?()
        guard let post = olderPosts.first(where: { $0.id == postID && $0.author.id == authorID })
        else { throw SpaceError.NotFound }
        return post
    }

    func saveVideo(_ picture: String, to file: URL) throws {
        try reach()
        if let video {
            try FileManager.default.copyItem(at: video, to: file)
        } else {
            try Data().write(to: file)
        }
    }

    func picture(_ id: String) async throws -> Data {
        if let onPicture { return try await onPicture(id) }
        if failsPictures { throw SpaceError.Network }
        return try testPicture()
    }

    func like(_ post: SpacePost, _ liked: Bool) async throws {
        if let onLike {
            try await onLike(post, liked)
        } else {
            try reach()
        }
        self.liked.append(liked)
        let posts = pages[0].posts.map { shown in
            var shown = shown
            if shown.id == post.id { shown.liked = liked }
            return shown
        }
        pages[0] = SpacePage(posts: posts, next: pages[0].next)
    }

    func publish(_ photos: [SpaceUpload], _ caption: String, request: String) throws -> SpacePost {
        publishRequests.append(request)
        publishedClips += photos.map(\.clip)
        try reach()
        if let post = published[request] { return post }
        let post = Self.post(9, by: Self.noor, caption: caption, images: photos.count)
        published[request] = post
        pages[0] = SpacePage(posts: [post] + pages[0].posts, next: pages[0].next)
        ownPages[0] = SpacePage(posts: [post] + ownPages[0].posts, next: ownPages[0].next)
        try answer()
        return post
    }

    func delete(_ postID: String) throws {
        try reach()
        func kept(_ page: SpacePage) -> SpacePage {
            SpacePage(posts: page.posts.filter { $0.id != postID }, next: page.next)
        }
        pages = pages.map(kept)
        ownPages = ownPages.map(kept)
    }

    func comments(on post: SpacePost) throws -> [SpaceComment] {
        try reach()
        return discussion
    }

    func comment(on post: SpacePost, id: String, text: String) throws {
        try reach()
        discussion.append(SpaceComment(id: id, author: Self.noor, text: text, canDelete: true))
        try answer()
    }

    func deleteComment(_ commentID: String, on postID: String) throws { try reach() }

    func addFriend(_ username: String) throws -> FriendState { throw SpaceError.NotFound }

    func accept(_ requestID: String) throws {
        try reach()
        var sol = Self.sol
        sol.name = "Sol"
        circle = SpacePeople(
            friends: circle.friends + [SpaceFriend(person: sol, unread: false, last: nil)],
            requests: [], sent: [])
    }

    func removeRequest(_ requestID: String) throws { try reach() }
    func unfriend(_ friendID: String) throws { try reach() }
    func poke(_ friendID: String) throws { try reach() }
    func messages(with friendID: String, before cursor: String?) throws -> SpaceThread {
        try reach()
        if let cursor, let page = Int(cursor) { return olderThreads[page] }
        return SpaceThread(messages: thread, earlier: olderThreads.isEmpty ? nil : "0")
    }

    func send(_ text: String, to friendID: String, quoting quote: SpaceQuote?) throws
        -> SpaceMessage
    {
        try reach()
        if let refusal { throw refusal }
        return SpaceMessage(id: "m1", mine: true, text: text, quote: quote)
    }

    func love(_ messageID: String, _ loved: Bool) throws {
        try reach()
        thread = thread.map { message in
            var message = message
            if message.id == messageID { message.loved = loved }
            return message
        }
    }

    func markRead(_ friendID: String) throws { try reach() }
}

@MainActor
func openSpace(_ fake: FakeSpace = FakeSpace()) async throws -> SpaceModel {
    let model = SpaceModel(live: .scratch)
    #expect(model.posts.isEmpty && model.friends.isEmpty && model.phase == .opening)
    await model.attach(fake)
    model.show(FakeSpace.noor)
    try await model.refresh()
    #expect(model.phase == .ready)
    return model
}

private func draft(_ caption: String) -> PostDraft {
    var draft = PostDraft()
    draft.photos = ["lake", "alpine"]
    draft.caption = caption
    return draft
}

extension SpaceModel {
    fileprivate func publish(_ draft: PostDraft) async -> String? {
        let photo = SpaceUpload(jpeg: Data(), width: 3, height: 2)
        return try? await publish(
            draft.photos.map { _ in photo }, draft.caption, request: draft.request)
    }
}

@MainActor
struct LiveModelTests {
    @Test func aLikeThatFailsIsUndone() async throws {
        let fake = FakeSpace()
        let model = try await openSpace(fake)
        fake.isOffline = true
        let sending = model.toggleLike("3")
        #expect(model.post("3")?.liked == true)
        #expect(await sending?.value == false)
        #expect(model.post("3")?.liked == false)
        #expect(model.notice == "Couldn't save your like.")
        #expect(model.toggleLike("1") == nil)
    }

    @Test func quickLikesReachTheServerInOrder() async throws {
        let fake = FakeSpace()
        let model = try await openSpace(fake)
        model.toggleLike("3")
        #expect(await model.toggleLike("3")?.value == true)
        #expect(fake.liked == [true, false])
    }

    @Test func aRefreshThatALikeOvertookIsDropped() async throws {
        let fake = FakeSpace()
        let model = try await openSpace(fake)
        var sending: Task<Bool, Never>?
        fake.beforeFeedAnswers = {
            fake.beforeFeedAnswers = nil
            sending = model.toggleLike("3")
        }
        try await model.refresh()
        #expect(model.post("3")?.liked == true)
        #expect(await sending?.value == true)
    }

    @Test func aCommentThatFailsGoesBackToItsField() async throws {
        let fake = FakeSpace()
        let model = try await openSpace(fake)
        await model.loadComments("3")
        fake.isOffline = true
        let sending = model.addComment("3", " Lovely light ")
        #expect(model.comments("3").map(\.text) == ["Lovely light"])
        #expect(model.commentCount(FakeSpace.post(3)) == 1)
        #expect(await sending?.value == false)
        #expect(model.comments("3").isEmpty && model.commentCount(FakeSpace.post(3)) == 0)
        #expect(model.notice == "Couldn't post your comment.")
        #expect(model.takeUnsent(.comment(postID: "3")) == "Lovely light")
        #expect(model.takeUnsent(.comment(postID: "3")) == nil)
    }

    @Test func aCommentTheServerTookIsNotOfferedAgain() async throws {
        let fake = FakeSpace()
        let model = try await openSpace(fake)
        await model.loadComments("3")
        fake.failsAfterAccepting = true
        #expect(await model.addComment("3", "Lovely light")?.value == true)
        let posted = try #require(model.comments("3").first)
        #expect(UUID(uuidString: posted.id) != nil && !posted.isSending)
        #expect(model.comments("3").count == 1)
        #expect(model.notice == nil && model.unsent.isEmpty)
    }

    @Test func aPublishedPostComesFirst() async throws {
        let model = try await openSpace()
        #expect(await model.publish(draft("Lunch")) == "9")
        #expect(model.posts.map(\.id) == ["9", "3", "2", "1"])
        #expect(model.posts.first?.caption == "Lunch")
    }

    @Test func retryingAPostReusesItsRequest() async throws {
        let fake = FakeSpace()
        let model = try await openSpace(fake)
        let draft = draft("Lunch")
        fake.failsAfterAccepting = true
        #expect(await model.publish(draft) == nil)
        try await model.refresh()
        #expect(model.posts.map(\.id) == ["9", "3", "2", "1"])
        #expect(await model.publish(draft) == "9")
        #expect(model.posts.map(\.id) == ["9", "3", "2", "1"])
        #expect(fake.publishRequests == [draft.request, draft.request])
    }

    @Test func editingAPostAfterAFailureTakesANewRequest() async throws {
        let fake = FakeSpace()
        let model = try await openSpace(fake)
        var draft = draft("Lunch")
        fake.isOffline = true
        #expect(await model.publish(draft) == nil)
        #expect(model.posts.map(\.id) == ["3", "2", "1"])
        draft.caption = "Late lunch"
        #expect(await model.publish(draft) == nil)
        draft.photos.swapAt(0, 1)
        #expect(await model.publish(draft) == nil)
        #expect(Set(fake.publishRequests).count == 3)
    }

    @Test func aClipIsSentWithItsCoverAndAgainAfterAFailure() async throws {
        let fake = FakeSpace()
        let model = try await openSpace(fake)
        let clip = SpaceClip(file: .temporaryDirectory.appending(path: "a.mp4"), milliseconds: 900)
        let photo = SpaceUpload(jpeg: Data(), width: 3, height: 2)
        let cover = SpaceUpload(jpeg: Data(), width: 3, height: 2, clip: clip)
        fake.isOffline = true
        await #expect(throws: SpaceError.Network) {
            try await model.publish([photo, cover], "Mixed", request: "one")
        }
        fake.isOffline = false
        #expect(try await model.publish([photo, cover], "Mixed", request: "one") == "9")
        #expect(fake.publishedClips == [nil, clip, nil, clip])
        #expect(model.posts.first?.images.count == 2)
    }

    @Test func aHeartThatFailsIsUndone() async throws {
        let fake = FakeSpace()
        fake.thread = [
            SpaceMessage(id: "m1", mine: true, text: "Around this weekend?", loved: true),
            SpaceMessage(id: "m2", mine: false, text: "Always."),
        ]
        let model = try await openSpace(fake)
        await model.loadMessages("mira")
        #expect(model.toggleHeart("m1", from: "mira") == nil)
        #expect(await model.toggleHeart("m2", from: "mira")?.value == true)
        #expect(fake.thread.map(\.loved) == [true, true])
        fake.isOffline = true
        let sending = model.toggleHeart("m2", from: "mira")
        #expect(model.messages("mira").map(\.loved) == [true, false])
        #expect(await sending?.value == false)
        #expect(model.messages("mira").map(\.loved) == [true, true])
        #expect(model.notice == "Couldn't save your heart.")
    }

    @Test func acceptingARequestMakesAFriend() async throws {
        let fake = FakeSpace()
        let model = try await openSpace(fake)
        fake.isOffline = true
        #expect(await model.accept("7")?.value == false)
        #expect(model.friends.map(\.id) == ["mira"] && model.requests.map(\.id) == ["7"])
        #expect(model.notice == "Couldn't accept the request.")
        fake.isOffline = false
        let sending = model.accept("7")
        #expect(model.friend("sol")?.name == "@solbysea" && model.requests.isEmpty)
        #expect(await sending?.value == true)
        try await model.refresh()
        #expect(model.friend("sol")?.name == "Sol")
    }

    @Test func removingAFriendTakesTheirPostsAndCanBeUndone() async throws {
        let fake = FakeSpace()
        let model = try await openSpace(fake)
        fake.isOffline = true
        let sending = model.unfriend("mira")
        #expect(model.friends.isEmpty && model.posts.map(\.id) == ["1"])
        #expect(await sending?.value == false)
        #expect(model.friends.map(\.id) == ["mira"])
        #expect(model.posts.map(\.id) == ["3", "2", "1"])
        #expect(model.notice == "Couldn't remove Mira.")
    }

    @Test func aMessageThatFailsGoesBackToItsField() async throws {
        let fake = FakeSpace()
        let model = try await openSpace(fake)
        fake.isOffline = true
        let quote = SpaceQuote(postID: "3", index: 0, picture: "photo/3/0")
        #expect(await model.send("mira", "Hello", nil)?.value == false)
        #expect(await model.send("mira", "That light", quote)?.value == false)
        #expect(model.messages("mira").isEmpty && model.last("mira") == nil)
        #expect(model.takeUnsent(.message(friendID: "mira")) == "Hello")
        #expect(model.takeUnsent(.reply(postID: "3")) == "That light")
    }

    @Test func olderMessagesSurviveARefresh() async throws {
        func said(_ id: Int) -> SpaceMessage {
            SpaceMessage(id: String(id), mine: false, text: "Message \(id)")
        }
        let fake = FakeSpace()
        fake.thread = [said(5), said(6)]
        fake.olderThreads = [
            SpaceThread(messages: [said(3), said(4)], earlier: "1"),
            SpaceThread(messages: [said(1), said(2)], earlier: nil),
        ]
        let model = try await openSpace(fake)
        await model.loadMessages("mira")
        #expect(model.messages("mira").map(\.id) == ["5", "6"] && model.hasEarlier("mira"))
        await model.loadEarlier("mira")
        #expect(model.messages("mira").map(\.id) == ["3", "4", "5", "6"])
        fake.thread = [said(6), said(7)]
        await model.loadMessages("mira")
        #expect(model.messages("mira").map(\.id) == ["3", "4", "5", "6", "7"])
        await model.loadEarlier("mira")
        #expect(model.messages("mira").map(\.id) == (1...7).map(String.init))
        #expect(!model.hasEarlier("mira"))
        fake.thread = [said(20), said(21)]
        await model.loadMessages("mira")
        #expect(model.messages("mira").map(\.id) == ["20", "21"] && model.hasEarlier("mira"))
    }

    @Test func aQuotedPostIsFetchedWhenTheFeedLacksIt() async throws {
        let fake = FakeSpace()
        fake.olderPosts = [FakeSpace.post(0, caption: "Long ago")]
        let model = try await openSpace(fake)
        #expect(model.post("0") == nil)
        try await model.fetchPost("0", by: "mira")
        #expect(model.post("0")?.caption == "Long ago")
        #expect(model.posts.map(\.id) == ["3", "2", "1"])
        #expect(await model.toggleLike("0")?.value == true)
        #expect(model.post("0")?.liked == true)
        fake.olderPosts = []
        try await model.fetchPost("0", by: "mira")
        #expect(model.post("0") == nil)
        fake.isOffline = true
        await #expect(throws: SpaceError.Network) { try await model.fetchPost("0", by: "mira") }
    }

    @Test func theProfileHasOwnPostsTheFeedLacks() async throws {
        let fake = FakeSpace()
        fake.savedOwn = [FakeSpace.post(0, by: FakeSpace.noor)]
        fake.ownPages[0] = SpacePage(posts: fake.ownPages[0].posts, next: "1")
        fake.ownPages.append(
            SpacePage(posts: [FakeSpace.post(-1, by: FakeSpace.noor)], next: nil))
        let model = try await openSpace(fake)
        #expect(model.posts.map(\.id) == ["3", "2", "1"])
        #expect(model.ownPosts.map(\.id) == ["1", "0"] && !model.hasMoreOwnPosts)
        #expect(model.post("0")?.author.id == "noor")

        await model.loadOwnPosts()
        #expect(model.ownPosts.map(\.id) == ["1", "0"] && model.hasMoreOwnPosts)
        await model.loadMoreOwnPosts()
        #expect(model.ownPosts.map(\.id) == ["1", "0", "-1"] && !model.hasMoreOwnPosts)
        await model.loadOwnPosts()
        #expect(model.ownPosts.map(\.id) == ["1", "0", "-1"])
        fake.isOffline = true
        await model.loadOwnPosts()
        #expect(model.ownPosts.map(\.id) == ["1", "0", "-1"] && model.notice == nil)
    }

    @Test func theProfileFollowsPublishingAndDeleting() async throws {
        let fake = FakeSpace()
        let model = try await openSpace(fake)
        await model.loadOwnPosts()
        #expect(await model.publish(draft("Lunch")) == "9")
        #expect(model.ownPosts.map(\.id) == ["9", "1", "0"])

        let deleting = model.removePost("0")
        #expect(model.ownPosts.map(\.id) == ["9", "1"] && model.post("0") == nil)
        #expect(await deleting?.value == true)
        await model.loadOwnPosts()
        #expect(model.ownPosts.map(\.id) == ["9", "1"])

        fake.isOffline = true
        #expect(await model.removePost("1")?.value == false)
        #expect(model.ownPosts.map(\.id) == ["9", "1"])
        #expect(model.notice == "Couldn't delete the post.")
    }

    @Test func anOwnPostsAnswerThatAChangeOvertookIsDropped() async throws {
        let fake = FakeSpace()
        let model = try await openSpace(fake)
        await model.loadOwnPosts()
        fake.beforeOwnAnswers = {
            fake.beforeOwnAnswers = nil
            _ = await model.publish(draft("Lunch"))
            _ = await model.removePost("0")?.value
        }
        await model.loadOwnPosts()
        #expect(model.ownPosts.map(\.id) == ["9", "1"])

        fake.ownPages = [
            SpacePage(posts: [FakeSpace.post(1, by: FakeSpace.noor)], next: "1"),
            SpacePage(posts: [FakeSpace.post(0, by: FakeSpace.noor)], next: nil),
        ]
        await model.loadOwnPosts()
        fake.beforeOwnAnswers = {
            fake.beforeOwnAnswers = nil
            _ = await model.removePost("1")?.value
        }
        await model.loadMoreOwnPosts()
        #expect(model.post("1") == nil && model.post("0") == nil)
    }

    @Test func aVideoThatFailsToLoadSaysSo() async throws {
        let fake = FakeSpace()
        let model = try await openSpace(fake)
        let file = try #require(await model.saveVideo("photo/3/0"))
        #expect(FileManager.default.fileExists(atPath: file.path))
        fake.isOffline = true
        #expect(await model.saveVideo("photo/3/0") == nil)
        #expect(model.notice == "Couldn't load the video.")
        model.detach()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func pagesFollowTheCursorAndSurviveARefresh() async throws {
        let fake = FakeSpace()
        fake.pages = [
            SpacePage(posts: [FakeSpace.post(8), FakeSpace.post(7)], next: "1"),
            SpacePage(posts: [FakeSpace.post(6), FakeSpace.post(5)], next: "2"),
            SpacePage(posts: [FakeSpace.post(4)], next: nil),
        ]
        let model = try await openSpace(fake)
        #expect(model.hasMore)
        await model.loadMore()
        #expect(model.posts.map(\.id) == ["8", "7", "6", "5"])
        fake.pages[0] = SpacePage(posts: [FakeSpace.post(9), FakeSpace.post(8)], next: "1b")
        try await model.refresh()
        #expect(model.posts.map(\.id) == ["9", "8", "7", "6", "5"])
        await model.loadMore()
        #expect(model.posts.map(\.id) == ["9", "8", "7", "6", "5", "4"])
        #expect(!model.hasMore)
        fake.pages = [SpacePage(posts: [FakeSpace.post(12), FakeSpace.post(11)], next: nil)]
        try await model.refresh()
        #expect(model.posts.map(\.id) == ["12", "11"])
    }

    @Test func savedContentStaysWhenARefreshFails() async throws {
        let fake = FakeSpace()
        fake.isOffline = true
        let model = SpaceModel(live: .scratch)
        await model.attach(fake)
        await #expect(throws: SpaceError.Network) { try await model.refresh() }
        #expect(model.phase == .unreachable && model.notice == nil)

        fake.saved = fake.pages[0].posts
        fake.savedCircle = fake.circle
        await model.attach(fake)
        #expect(model.phase == .ready && model.posts.count == 3)
        #expect(model.unreadIDs == ["mira"])
        await model.pullToRefresh()
        #expect(model.phase == .ready && model.posts.count == 3)
        #expect(model.notice == "You're offline. Showing what was saved.")

        model.detach()
        #expect(model.posts.isEmpty && model.friends.isEmpty && model.requests.isEmpty)
        #expect(model.phase == .opening && model.me.id.isEmpty)
    }

    @Test func aWidgetTapWaitsForTheFeed() async throws {
        let store = WidgetStore.scratch
        let fake = FakeSpace()
        let model = SpaceModel(live: store)
        await model.attach(fake)
        try await model.refresh()
        model.saveWidget(["mira", "sol"])
        #expect(model.widgetIDs == ["mira"])
        await model.finishWidget()
        let link = try #require(store.snapshot?.content.post?.link(to: 0))

        let restarted = SpaceModel(live: store)
        restarted.open(link)
        #expect(restarted.deepLinkPost == nil)
        fake.pages = [SpacePage(posts: [FakeSpace.post(4), FakeSpace.post(3)], next: nil)]
        await restarted.attach(fake)
        try await restarted.refresh()
        #expect(restarted.deepLinkPost?.postID == "3" && !restarted.deepLinkSettings)

        restarted.deepLinkPost = nil
        await restarted.finishWidget()
        restarted.open(link)
        #expect(restarted.deepLinkPost == nil && !restarted.deepLinkSettings)
        let next = try #require(store.snapshot?.content.post?.link(to: 0))
        restarted.detach()
        restarted.open(next)
        await restarted.attach(fake)
        try await restarted.refresh()
        #expect(restarted.deepLinkPost == nil && !restarted.deepLinkSettings)
    }
}

@Test @MainActor
func theWidgetPrintGoesWhenItsPersonDoes() async throws {
    let store = WidgetStore.scratch
    let model = SpaceModel(live: store)
    let fake = FakeSpace()
    await model.attach(fake)
    model.show(FakeSpace.noor)
    try await model.refresh()
    model.saveWidget(["mira"])
    await model.finishWidget()
    let snapshot = try #require(store.snapshot)
    #expect(snapshot.content.post?.name == "Mira")
    #expect(try #require(snapshot.files[WidgetPost.photo(0)]).count < 400_000)
    model.saveWidget([])
    await model.finishWidget()
    #expect(store.snapshot == nil)
}

@MainActor
func wait(until isTrue: () -> Bool) async throws {
    for _ in 0..<200 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
    #expect(isTrue())
}

@MainActor
private final class TestClock {
    var now = Date.now
}

@MainActor
private final class PictureTracker {
    var active = 0
    var peak = 0
    var started: [String] = []
    private var autoFinish: Data?
    private var waiting: [String: CheckedContinuation<Data, any Error>] = [:]
    private var arrival: CheckedContinuation<Void, Never>?
    private var arrivalTarget = 0

    func enter(_ id: String) async throws -> Data {
        started.append(id)
        if let autoFinish { return autoFinish }
        active += 1
        peak = max(peak, active)
        if active >= arrivalTarget, let arrival {
            self.arrival = nil
            arrival.resume()
        }
        defer { active -= 1 }
        return try await withCheckedThrowingContinuation { waiting[id] = $0 }
    }

    func waitUntilActive(_ count: Int) async {
        guard active < count else { return }
        arrivalTarget = count
        await withCheckedContinuation { arrival = $0 }
    }

    func waitUntilStarted(_ count: Int) async {
        while started.count < count { await Task.yield() }
    }

    func finish(_ id: String, with data: Data) {
        waiting.removeValue(forKey: id)?.resume(returning: data)
    }

    func finishAll(with data: Data) {
        autoFinish = data
        let pending = waiting
        waiting = [:]
        for continuation in pending.values { continuation.resume(returning: data) }
    }
}

@Test @MainActor
func aBackgroundRefreshOnlyChangesTheWidget() async throws {
    let store = WidgetStore.scratch
    let fake = FakeSpace()
    let clock = TestClock()
    let model = SpaceModel(live: store)
    model.now = { clock.now }
    func refresh() async {
        try? await model.refresh()
        await model.finishWidget()
    }
    await model.attach(fake)
    await refresh()
    #expect(store.snapshot == nil)
    model.saveWidget(["mira"])
    await model.finishWidget()
    let first = try #require(store.snapshot)
    #expect(store.read()?.record?.published.postID == "3")
    #expect(first.files[WidgetPost.photo(0)] != nil)
    #expect(first.expires > .now + 23 * 60 * 60)

    clock.now += 60 * 60
    await refresh()
    #expect(store.snapshot?.expires == first.expires)

    clock.now += 5 * 60 * 60 + 1
    await refresh()
    let renewed = try #require(store.snapshot)
    #expect(renewed.content == first.content && renewed.expires > first.expires)
    fake.pages = [SpacePage(posts: [FakeSpace.post(4), FakeSpace.post(3)], next: nil)]
    await refresh()
    #expect(store.read()?.record?.published.postID == "4")
    let latest = try #require(store.snapshot)
    fake.isOffline = true
    await refresh()
    #expect(store.snapshot?.expires == latest.expires)
    #expect(fake.timesSeen == 0 && model.notice == nil)

    fake.saved = fake.pages[0].posts
    fake.savedCircle = fake.circle
    let restarted = SpaceModel(live: store)
    clock.now += 7 * 60 * 60
    restarted.now = { clock.now }
    await restarted.attach(fake)
    await restarted.finishWidget()
    #expect(restarted.phase == .ready && store.snapshot?.expires == latest.expires)

    restarted.detach()
    #expect(store.snapshot == nil && store.read()?.ids == ["mira"])
    restarted.forgetWidget()
    #expect(store.read()?.ids.isEmpty == true)
}

@Test @MainActor
func aFailedFirstPictureKeepsThePublishedWidgetAndRetries() async throws {
    let store = WidgetStore.scratch
    let fake = FakeSpace()
    let model = SpaceModel(live: store)
    await model.attach(fake)
    try await model.refresh()
    model.saveWidget(["mira"])
    await model.finishWidget()
    let first = try #require(store.snapshot)
    #expect(store.read()?.record?.published.postID == "3")

    fake.failsPictures = true
    fake.pages = [SpacePage(posts: [FakeSpace.post(4), FakeSpace.post(3)], next: nil)]
    try await model.refresh()
    await model.finishWidget()
    #expect(store.read()?.record?.published.postID == "3")
    #expect(store.snapshot?.content == first.content)
    #expect(store.snapshot?.files[WidgetPost.photo(0)] != nil)

    fake.failsPictures = false
    try await model.refresh()
    await model.finishWidget()
    #expect(store.read()?.record?.published.postID == "4")
    #expect(store.snapshot?.files[WidgetPost.photo(0)] != nil)
}

// A photo that is up is better than none, but not the photo of someone who was just taken off.
@Test @MainActor
func aFriendWhoIsTakenOffTheWidgetLeavesItEvenWithoutAPictureToReplaceThem() async throws {
    let store = WidgetStore.scratch
    let fake = FakeSpace()
    fake.circle = SpacePeople(
        friends: [FakeSpace.mira, FakeSpace.sol].map {
            SpaceFriend(person: $0, unread: false, last: nil)
        }, requests: [], sent: [])
    fake.pages = [
        SpacePage(posts: [FakeSpace.post(5, by: FakeSpace.sol), FakeSpace.post(3)], next: nil)
    ]
    let model = SpaceModel(live: store)
    await model.attach(fake)
    try await model.refresh()
    model.saveWidget(["mira"])
    await model.finishWidget()
    #expect(store.snapshot?.content.post?.name == "Mira")

    fake.onPicture = { _ in throw SpaceError.Network }
    model.saveWidget(["sol"])
    await model.finishWidget()
    #expect(store.snapshot?.content == WidgetContent(post: nil))
    #expect(store.snapshot?.files.isEmpty == true)

    fake.onPicture = nil
    try await model.refresh()
    await model.finishWidget()
    #expect(store.snapshot?.content.post?.username == "solbysea")
}

@Test @MainActor
func widgetUsesFirstPageKeepsPublishedPostAndFetchesOnTap() async throws {
    let store = WidgetStore.scratch
    let fake = FakeSpace()
    fake.circle = SpacePeople(
        friends: [
            SpaceFriend(person: FakeSpace.mira, unread: false, last: nil),
            SpaceFriend(person: FakeSpace.sol, unread: false, last: nil),
        ], requests: [], sent: [])
    fake.pages = [
        SpacePage(posts: [FakeSpace.post(3, by: FakeSpace.mira)], next: "1"),
        SpacePage(posts: [FakeSpace.post(2, by: FakeSpace.sol)], next: nil),
    ]
    let model = SpaceModel(live: store)
    await model.attach(fake)
    try await model.refresh()

    model.saveWidget(["sol"])
    await model.finishWidget()
    #expect(store.snapshot?.content == WidgetContent(post: nil))
    await model.loadMore()
    #expect(model.posts.map(\.id) == ["3", "2"])
    model.saveWidget(["sol"])
    await model.finishWidget()
    #expect(store.snapshot?.content == WidgetContent(post: nil))

    model.saveWidget(["mira"])
    await model.finishWidget()
    let published = try #require(store.snapshot)
    let link = try #require(published.content.post?.link(to: 0))
    #expect(store.read()?.record?.published.postID == "3")

    fake.pages = [SpacePage(posts: [FakeSpace.post(4, by: FakeSpace.sol)], next: nil)]
    fake.olderPosts = [FakeSpace.post(3, by: FakeSpace.mira)]
    let restarted = SpaceModel(live: store)
    restarted.open(link)
    await restarted.attach(fake)
    try await restarted.refresh()
    await restarted.finishLink()
    await restarted.finishWidget()
    #expect(restarted.deepLinkPost == SpaceModel.PostLink(postID: "3", page: 0))
    #expect(restarted.post("3")?.id == "3")
    #expect(store.read()?.record?.published.postID == "3")
    #expect(store.snapshot?.content == published.content)

    fake.isOffline = true
    try? await restarted.refresh()
    await restarted.finishWidget()
    #expect(store.read()?.record?.published.postID == "3")

    fake.isOffline = false
    fake.olderPosts = []
    try await restarted.refresh()
    await restarted.finishWidget()
    #expect(store.read()?.record?.published.postID == nil)
    #expect(store.snapshot?.content == WidgetContent(post: nil))
}

@Test @MainActor
func revokingWhenNothingIsPublishedDoesNothing() async throws {
    let store = WidgetStore.scratch
    let fake = FakeSpace()
    let model = SpaceModel(live: store)
    #expect(!FileManager.default.fileExists(atPath: store.settings.path))
    #expect(!store.snapshots.isPublished)

    await model.attach(fake)
    try await model.refresh()
    await model.finishWidget()
    model.detach()
    #expect(!FileManager.default.fileExists(atPath: store.settings.path))
    #expect(!store.snapshots.isPublished)
}

@Test @MainActor
func picturesLoadSixAtATimeAndSkipWhatWasScrolledPast() async throws {
    let sample = try testPicture()
    let fake = FakeSpace()
    let tracker = PictureTracker()
    fake.onPicture = { id in try await tracker.enter(id) }

    let pictures = SpacePictures()
    pictures.attach(fake)
    let size = CGSize(width: 200, height: 200)
    let tasks = (0..<10).map { index in
        Task { await pictures.image("p\(index)", filling: size) }
    }
    await tracker.waitUntilActive(6)
    for _ in 0..<20 { await Task.yield() }
    #expect(tracker.started == (0..<6).map { "p\($0)" })

    tasks[0].cancel()
    tasks[8].cancel()
    tracker.finish("p0", with: sample)
    #expect(await tasks[0].value == nil && pictures.decoded("p0") == nil)
    await tracker.waitUntilStarted(7)
    #expect(tracker.started.last == "p9" && tracker.peak == 6)

    tracker.finishAll(with: sample)
    for index in [1, 2, 3, 4, 5, 6, 7, 9] { #expect(await tasks[index].value != nil) }
    #expect(await tasks[8].value == nil && !tracker.started.contains("p8"))
}

@Test @MainActor
func offlineToggleLikesAndFetchPostRespectLastConfirmedState() async throws {
    let fake = FakeSpace()
    fake.olderPosts = [FakeSpace.post(0, caption: "Old")]
    fake.thread = [SpaceMessage(id: "m2", mine: false, text: "Always.")]
    let model = try await openSpace(fake)
    try await model.fetchPost("0", by: "mira")
    await model.loadMessages("mira")

    fake.isOffline = true
    let feedFirst = model.toggleLike("3")
    let feedSecond = model.toggleLike("3")
    _ = await feedFirst?.value
    _ = await feedSecond?.value
    #expect(model.post("3")?.liked == false && model.post("3")?.likes == 0)

    let visitFirst = model.toggleLike("0")
    let visitSecond = model.toggleLike("0")
    _ = await visitFirst?.value
    _ = await visitSecond?.value
    #expect(model.post("0")?.liked == false && model.post("0")?.likes == 0)

    let heartFirst = model.toggleHeart("m2", from: "mira")
    let heartSecond = model.toggleHeart("m2", from: "mira")
    _ = await heartFirst?.value
    _ = await heartSecond?.value
    #expect(model.messages("mira").first { $0.id == "m2" }?.loved == false)

    fake.isOffline = false
    var attempts = 0
    fake.onLike = { _, _ in
        attempts += 1
        if attempts == 2 {
            fake.isOffline = true
            throw SpaceError.Network
        }
    }
    let likeOK = model.toggleLike("3")
    let unlikeFail = model.toggleLike("3")
    #expect(await likeOK?.value == true)
    #expect(await unlikeFail?.value == false)
    #expect(model.post("3")?.liked == true && model.post("3")?.likes == 1)
    fake.isOffline = false

    fake.onLike = nil
    var overtaking: Task<Bool, Never>?
    fake.beforePostAnswers = {
        fake.beforePostAnswers = nil
        overtaking = model.toggleLike("0")
    }
    try await model.fetchPost("0", by: "mira")
    #expect(model.post("0")?.liked == true)
    #expect(await overtaking?.value == true)
}

@Test @MainActor
func detachingMidAttachDropsCachedContentAndWidget() async throws {
    let store = WidgetStore.scratch
    store.save(WidgetSettings(ids: ["mira"]))
    let fake = FakeSpace()
    fake.saved = fake.pages[0].posts
    fake.savedCircle = fake.circle
    let model = SpaceModel(live: store)
    fake.beforeSavedPostsAnswers = {
        fake.beforeSavedPostsAnswers = nil
        model.detach()
    }
    await model.attach(fake)
    await model.finishWidget()
    #expect(model.posts.isEmpty && model.friends.isEmpty && model.phase == .opening)
    #expect(store.snapshot == nil)
}

@Test @MainActor
func anOpenPostStaysWhenARefreshDropsItFromTheFeed() async throws {
    let fake = FakeSpace()
    let model = try await openSpace(fake)
    SpaceUI().openPost("3", in: model)
    fake.pages = [SpacePage(posts: [FakeSpace.post(8), FakeSpace.post(7)], next: nil)]
    try await model.refresh()
    #expect(model.posts.map(\.id) == ["8", "7"])
    #expect(model.post("3")?.id == "3" && model.post("2") == nil)
}

@Test @MainActor
func aPostOpenedFromTheProfileFollowsTheProfile() async throws {
    let fake = FakeSpace()
    let model = try await openSpace(fake)
    await model.loadOwnPosts()
    SpaceUI().openPost("0", in: model)
    #expect(model.post("0")?.likes == 0)
    var liked = FakeSpace.post(0, by: FakeSpace.noor)
    liked.likes = 4
    fake.ownPages = [SpacePage(posts: [liked], next: nil)]
    await model.loadOwnPosts()
    #expect(model.post("0")?.likes == 4)

    liked.likes = 5
    fake.olderPosts = [liked]
    try await model.fetchPost("0", by: "noor")
    #expect(model.post("0")?.likes == 5)
}

@Test @MainActor
func aPageThatARefreshOvertookIsAskedForAgain() async throws {
    let fake = FakeSpace()
    fake.pages = [
        SpacePage(posts: [FakeSpace.post(9)], next: "1"),
        SpacePage(posts: [FakeSpace.post(8)], next: nil),
        SpacePage(posts: [FakeSpace.post(7)], next: nil),
    ]
    let model = try await openSpace(fake)
    fake.beforeFeedAnswers = {
        fake.beforeFeedAnswers = nil
        fake.pages[0] = SpacePage(posts: [FakeSpace.post(10)], next: "2")
        try? await model.refresh()
    }
    await model.loadMore()
    #expect(model.posts.map(\.id) == ["10", "7"] && !model.hasMore && !model.feedFailed)
}

@Test @MainActor
func nothingOfOneSignInIsLeftForTheNext() async throws {
    let model = try await openSpace()
    model.keep("Half a thought", as: .message(friendID: "mira"))
    model.deepLinkPost = SpaceModel.PostLink(postID: "3", page: 0)
    model.deepLinkSettings = true
    model.detach()
    #expect(model.deepLinkPost == nil && !model.deepLinkSettings)
    // The chat goes with the stage, and that is after `detach`.
    model.keep("Half a thought", as: .message(friendID: "mira"))
    await model.attach(FakeSpace())
    #expect(model.unsent.isEmpty)
}

@Test @MainActor
func wordsThatCouldNotBeSentDoNotReplaceNewerOnes() async throws {
    let fake = FakeSpace()
    let model = try await openSpace(fake)
    fake.isOffline = true
    let comment = model.addComment("3", "First")
    model.keep("Second", as: .comment(postID: "3"))
    #expect(await comment?.value == false)
    #expect(model.takeUnsent(.comment(postID: "3")) == "First\nSecond")
    let message = model.send("mira", "First", nil)
    model.keep("Second", as: .message(friendID: "mira"))
    #expect(await message?.value == false)
    #expect(model.takeUnsent(.message(friendID: "mira")) == "First\nSecond")
}

@Test @MainActor
func missingPicturesAreAskedForAgainAndOnlyTheServerCallsThemGone() async throws {
    let fake = FakeSpace()
    let model = try await openSpace(fake)
    let size = CGSize(width: 40, height: 40)
    fake.onPicture = { _ in throw SpaceError.Network }
    #expect(await model.pictures.image("photo/3/0", filling: size) == nil)
    #expect(model.pictures.gone.isEmpty)
    fake.onPicture = { _ in throw SpaceError.NotFound }
    #expect(await model.pictures.image("photo/2/0", filling: size) == nil)
    #expect(model.pictures.gone == ["photo/2/0"])

    let attempt = model.pictures.attempt
    fake.isOffline = true
    try? await model.refresh()
    #expect(model.pictures.attempt == attempt)
    fake.isOffline = false
    try await model.refresh()
    #expect(model.pictures.attempt == attempt + 1)
}

@Test @MainActor
func theEndOfTheFeedSaysWhetherItIsTheEnd() async throws {
    let fake = FakeSpace()
    fake.saved = fake.pages[0].posts
    fake.savedCircle = fake.circle
    fake.pages = [
        SpacePage(posts: [FakeSpace.post(3)], next: "1"),
        SpacePage(posts: [FakeSpace.post(2)], next: nil),
    ]
    let model = SpaceModel(live: .scratch)
    await model.attach(fake)
    #expect(!model.hasReadFeed && !model.hasMore && !model.feedFailed)
    fake.isOffline = true
    await model.loadEarlierPosts()
    #expect(model.feedFailed)
    fake.isOffline = false
    await model.loadEarlierPosts()
    #expect(model.hasReadFeed && model.hasMore && !model.feedFailed)
    fake.isOffline = true
    await model.loadMore()
    #expect(model.feedFailed && model.hasMore)
    fake.isOffline = false
    await model.loadEarlierPosts()
    #expect(!model.hasMore && !model.feedFailed && model.posts.map(\.id) == ["3", "2"])
}

@Test @MainActor
func aFriendWhoHasNotOpenedSpaceIsNamed() async throws {
    let fake = FakeSpace()
    let model = try await openSpace(fake)
    fake.refusal = SpaceError.FriendNotReady
    #expect(await model.send("mira", "Hello", nil)?.value == false)
    #expect(model.notice == "Ask @mirawalks to open Space, then try again.")
    #expect(model.takeUnsent(.message(friendID: "mira")) == "Hello")
    fake.refusal = SpaceError.Failed
    #expect(await model.send("mira", "Hello", nil)?.value == false)
    #expect(model.notice == "Couldn't send your message.")
}

@Test @MainActor
func anAlbumPublishesItsFirstPictures() async throws {
    let store = WidgetStore.scratch
    let fake = FakeSpace()
    fake.pages = [SpacePage(posts: [FakeSpace.post(4, images: 7)], next: nil)]
    let model = SpaceModel(live: store)
    await model.attach(fake)
    try await model.refresh()
    model.saveWidget(["mira"])
    await model.finishWidget()
    let album = try #require(store.snapshot)
    let post = try #require(album.content.post)
    #expect(post.videos == Array(repeating: false, count: 5))
    #expect(Set(album.files.keys) == Set((0..<5).map(WidgetPost.photo)))
    model.open(try #require(post.link(to: 4)))
    #expect(model.deepLinkPost == SpaceModel.PostLink(postID: "4", page: 4))
    model.deepLinkPost = nil
    model.open(try #require(post.link(to: 5)))
    #expect(model.deepLinkPost == nil)

    try store.snapshots.turn(to: 3, of: post.tap)
    try await model.refresh()
    await model.finishWidget()
    #expect(store.snapshots.page(of: try #require(store.snapshot?.content.post?.tap)) == 3)
    fake.pages = [SpacePage(posts: [FakeSpace.post(5, images: 2)], next: nil)]
    try await model.refresh()
    await model.finishWidget()
    let next = try #require(store.snapshot?.content.post)
    #expect(next.videos.count == 2 && store.snapshots.page(of: next.tap) == 0)
}

@Test @MainActor
func anAlbumThatOnlyPartlyLoadedIsFinishedLater() async throws {
    let store = WidgetStore.scratch
    let fake = FakeSpace()
    fake.pages = [SpacePage(posts: [FakeSpace.post(4, images: 3)], next: nil)]
    var asked = 0
    fake.onPicture = { id in
        asked += 1
        if id == "photo/4/1" { throw SpaceError.Network }
        return try testPicture()
    }
    let model = SpaceModel(live: store)
    await model.attach(fake)
    try await model.refresh()
    model.saveWidget(["mira"])
    await model.finishWidget()
    let short = try #require(store.read()?.record)
    #expect(short.published.content.post?.videos.count == 1)
    #expect(store.snapshot?.content == short.published.content)

    model.now = { .now + 60 }
    let before = asked
    try await model.refresh()
    await model.finishWidget()
    #expect(asked > before && store.read()?.record == short)

    fake.onPicture = nil
    try await model.refresh()
    await model.finishWidget()
    let whole = try #require(store.snapshot?.content.post)
    #expect(whole.videos.count == 3 && whole.tap == short.published.content.post?.tap)
}

@Test @MainActor
func aPostKeptOnTheWidgetIsShownInTheAppAndNotAskedForByEveryRead() async throws {
    let store = WidgetStore.scratch
    let fake = FakeSpace()
    fake.circle = SpacePeople(
        friends: [FakeSpace.mira, FakeSpace.sol].map {
            SpaceFriend(person: $0, unread: false, last: nil)
        }, requests: [], sent: [])
    let model = SpaceModel(live: store)
    await model.attach(fake)
    try await model.refresh()
    model.saveWidget(["mira"])
    await model.finishWidget()
    fake.pages = [SpacePage(posts: [FakeSpace.post(4, by: FakeSpace.sol)], next: nil)]
    fake.olderPosts = [FakeSpace.post(3)]
    try await model.refresh()
    await model.finishWidget()
    #expect(model.widgetPost == nil && model.previewPost(["mira"])?.id == "3")
    #expect(model.previewPost(["mira", "sol"])?.id == "4")

    let asked = fake.postsAsked
    fake.circle = SpacePeople(
        friends: fake.circle.friends + [
            SpaceFriend(person: FakeSpace.rafi, unread: false, last: nil)
        ],
        requests: [], sent: [])
    #expect(await model.markRead("mira")?.value == true)
    try await wait { model.friends.count == 3 }
    await model.finishWidget()
    #expect(fake.postsAsked == asked)
    try await model.refresh()
    await model.finishWidget()
    #expect(fake.postsAsked == asked + 1)

    let relaunched = SpaceModel(live: store)
    await relaunched.attach(fake)
    try await relaunched.refresh()
    await relaunched.finishWidget()
    #expect(relaunched.previewPost(["mira"])?.id == "3")

    model.saveWidget(["sol"])
    await model.finishWidget()
    #expect(model.previewPost(["mira"]) == nil)
}

@Test
func chosenFriendsSurviveAnOlderPublishedPost() throws {
    let store = WidgetStore.scratch
    let old = """
        {"ids":["mira"],"locked":false,"expired":false,"published":{"postID":"3","avatar":"",
        "content":{"locked":false,"post":{"tap":"\(UUID())","name":"Mira","isAlbum":true}}}}
        """
    try Data(old.utf8).write(to: store.settings)
    #expect(store.read() == WidgetSettings(ids: ["mira"]))
}

@Test
func theWidgetLabelChangesOnTime() {
    let made = Date(timeIntervalSince1970: 1_800_000_000.123)
    let fresh = made.postAgeChanges(from: made + 10, to: made + 24 * 60 * 60)
    #expect(fresh.count == 83)
    #expect(fresh.prefix(2).map { made.postAge(at: $0) } == ["1m", "2m"])
    #expect(fresh.suffix(2).map { made.postAge(at: $0) } == ["23h", "1d"])
    for (earlier, later) in zip(fresh, fresh.dropFirst()) {
        #expect(made.postAge(at: earlier) == made.postAge(at: later - 1))
        #expect(made.postAge(at: earlier) != made.postAge(at: later))
    }
    let old = made + 8 * 24 * 60 * 60
    #expect(made.postAgeChanges(from: old, to: old + 24 * 60 * 60).isEmpty)
}

@Test
func agesStayShort() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let ages = [now - 20, now - 5 * 60, now - 2 * 60 * 60, now - 3 * 24 * 60 * 60]
        .map { $0.postAge(at: now) }
    #expect(ages == ["now", "5m", "2h", "3d"])
    let old = now - 30 * 24 * 60 * 60
    #expect(old.postAge(at: now) == old.formatted(.dateTime.day().month(.abbreviated)))
    #expect(old.spokenPostAge(at: now) == old.postAge(at: now))
    #expect((now - 60).spokenPostAge(at: now) == "1 minute ago")
    #expect((now - 5 * 60).spokenPostAge(at: now) == "5 minutes ago")
    #expect((now - 60 * 60).spokenPostAge(at: now) == "1 hour ago")
    #expect((now - 2 * 24 * 60 * 60).spokenPostAge(at: now) == "2 days ago")
}

extension WidgetStore {
    static var scratch: Self {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return Self(
            settings: folder.appending(path: "settings.json"),
            snapshots: WidgetSnapshots(folder: folder.appending(path: "widget")))
    }

    var snapshot: WidgetSnapshots<WidgetContent>.Snapshot? {
        if case .current(let snapshot) = snapshots.read(at: .now) { snapshot } else { nil }
    }
}

private func testPicture() throws -> Data {
    let url = try #require(Bundle.main.url(forResource: "pwa-icon-192", withExtension: "png"))
    return try Data(contentsOf: url)
}
