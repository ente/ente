import Foundation
import Observation
import WidgetKit

@MainActor
@Observable
final class SpaceModel {
    nonisolated static let limits = spaceLimits()

    enum Phase { case opening, unreachable, ready }

    enum Draft: Hashable {
        case comment(postID: String)
        case reply(postID: String)
        case message(friendID: String)
    }

    struct PostLink: Equatable {
        let postID: String
        let page: Int
    }

    private enum Link {
        case post(PostLink, authorID: String?)
        case widgetSettings
    }

    // What the server last agreed to, for as long as taps on the same heart are on their way.
    private struct LikeTaps {
        var liked: Bool
        var pending = 0
    }

    private struct HeartTaps {
        var loved: [String: Bool] = [:]
        var last: SpaceLast?
        var pending = 0
    }

    private enum Part: Hashable {
        case feed, people, own
        case comments(postID: String)
        case messages(friendID: String)
    }

    private(set) var me: SpacePerson
    let pictures = SpacePictures()
    private(set) var phase: Phase
    private(set) var friends: [SpacePerson]
    private(set) var requests: [SpaceRequest]
    private(set) var sent: [SpaceRequest] = []
    private(set) var posts: [SpacePost]
    // The first page of the feed. The widget goes by it alone, however far someone scrolls.
    private var newest: [SpacePost] = []
    private var own: [SpacePost] = []
    private var visits: [String: SpacePost] = [:]
    // The post on the widget, once newer ones have pushed it off the first page.
    private var kept: SpacePost?
    private(set) var unreadIDs: Set<String>
    private(set) var unsent: [Draft: String] = [:]
    var notice: String?
    var deepLinkPost: PostLink?
    var deepLinkSettings = false

    private var discussions: [String: [SpaceComment]] = [:]
    private var commentCounts: [String: Int] = [:]
    private var conversations: [String: [SpaceMessage]] = [:]
    private var lasts: [String: SpaceLast] = [:]
    private var earlier: [String: String] = [:]
    private var next: String?
    private var ownNext: String?
    private var failed: Set<Part> = []
    private(set) var hasReadFeed = false
    private let store: WidgetStore
    private let guest: SpacePerson
    private var widget: WidgetSettings { didSet { store.save(widget) } }

    @ObservationIgnored private var source: (any SpaceSource)?
    @ObservationIgnored private var clock = 0
    @ObservationIgnored private var reads: [Part: Int] = [:]
    @ObservationIgnored private var writes: [Part: Int] = [:]
    @ObservationIgnored private var changes: [Part: Task<Bool, Never>] = [:]
    @ObservationIgnored private var known: Set<Part> = []
    @ObservationIgnored private var paging: Set<Part> = []
    @ObservationIgnored private var paged: Set<Part> = []
    @ObservationIgnored private var link: Link?
    @ObservationIgnored private var linkFetch: Task<Void, Never>?
    @ObservationIgnored private var likes: [String: LikeTaps] = [:]
    @ObservationIgnored private var hearts: [String: HeartTaps] = [:]
    @ObservationIgnored private var touched: [String: Int] = [:]
    @ObservationIgnored private var wanted: WidgetSettings.Record?
    @ObservationIgnored private var widgetUpdate: Task<Void, Never>?
    @ObservationIgnored var now = { Date.now }

    init(live store: WidgetStore) {
        self.store = store
        phase = .opening
        guest = SpacePerson(id: "", name: "", username: "", avatar: "")
        me = guest
        friends = []
        requests = []
        posts = []
        unreadIDs = []
        widget = store.read() ?? WidgetSettings(ids: [])
        wanted = widget.record
    }

    // MARK: Live content

    func attach(_ source: any SpaceSource) async {
        self.source = source
        pictures.attach(source)
        SpaceVideos.removeAll()
        if let posts = try? await source.savedPosts(), isAttached(source) {
            show(SpacePage(posts: posts, next: nil))
        }
        if let people = try? await source.savedPeople(), isAttached(source) { show(people) }
        if let posts = try? await source.savedOwnPosts(), isAttached(source) {
            showOwn(SpacePage(posts: posts, next: nil))
        }
    }

    func detach() {
        source = nil
        pictures.attach(nil)
        SpaceVideos.removeAll()
        me = guest
        friends = []
        requests = []
        sent = []
        posts = []
        newest = []
        own = []
        visits = [:]
        unreadIDs = []
        unsent = [:]
        notice = nil
        deepLinkPost = nil
        deepLinkSettings = false
        discussions = [:]
        commentCounts = [:]
        conversations = [:]
        lasts = [:]
        earlier = [:]
        next = nil
        ownNext = nil
        failed = []
        hasReadFeed = false
        likes = [:]
        hearts = [:]
        touched = [:]
        reads = [:]
        writes = [:]
        changes = [:]
        known = []
        paged = []
        link = nil
        linkFetch?.cancel()
        kept = nil
        phase = .opening
        revokeWidget()
    }

    func refresh() async throws {
        guard let source else { return }
        if phase == .unreachable { phase = .opening }
        do {
            async let feed: Void = reload(.feed)
            async let people: Void = reload(.people)
            _ = try await (feed, people)
            if isAttached(source) { pictures.retry() }
        } catch {
            if isAttached(source), phase == .opening { phase = .unreachable }
            throw error
        }
    }

    func pullToRefresh() async {
        do { try await refresh() } catch {
            guard source != nil else { return }
            notice =
                if case SpaceError.Network = error {
                    String(localized: "You're offline. Showing what was saved.")
                } else { SpaceRuntime.message(error) }
        }
    }

    var hasMore: Bool { next != nil }

    var feedFailed: Bool { failed.contains(.feed) }

    func loadMore() async {
        guard let source, paging.insert(.feed).inserted else { return }
        defer { paging.remove(.feed) }
        failed.remove(.feed)
        while let cursor = next {
            guard let page = try? await source.feed(after: cursor) else {
                if isAttached(source) { failed.insert(.feed) }
                return
            }
            guard isAttached(source) else { return }
            // A refresh can move the end of the feed while a page is on its way.
            guard next == cursor else { continue }
            let shown = Set(posts.map(\.id))
            page.posts.forEach(notePictures)
            posts += page.posts.filter { !shown.contains($0.id) }
            next = page.next
            paged.insert(.feed)
            return
        }
    }

    func loadEarlierPosts() async {
        if hasMore { await loadMore() } else { try? await refresh() }
    }

    func markFeedSeen() {
        guard let source else { return }
        Task { try? await source.markFeedSeen() }
    }

    private func isAttached(_ source: any SpaceSource) -> Bool { self.source === source }

    private func reload(_ part: Part) async throws {
        switch part {
        case .feed:
            do {
                try await read(part) {
                    try await $0.feed(after: nil)
                } show: {
                    hasReadFeed = true
                    failed.remove(part)
                    show($0)
                }
            } catch {
                failed.insert(part)
                throw error
            }
        case .own:
            try await read(part) {
                try await $0.ownPosts(after: nil)
            } show: {
                countComments(of: $0)
                showOwn($0)
            }
        case .people:
            try await read(part) {
                try await $0.people()
            } show: {
                show($0)
            }
        case .comments(let postID):
            guard let post = post(postID) else { return }
            try await read(part) {
                try await $0.comments(on: post)
            } show: {
                discussions[postID] = $0
                commentCounts[postID] = $0.count
            }
        case .messages(let friendID):
            try await read(part) {
                try await $0.messages(with: friendID, before: nil)
            } show: {
                show($0, with: friendID)
            }
        }
    }

    // Every change ends with a new read, so a read that a change or a newer read overtook has
    // nothing to add and is dropped.
    private func read<Content>(
        _ part: Part, _ fetch: @MainActor (any SpaceSource) async throws -> Content,
        show: (Content) -> Void
    ) async throws {
        guard let source else { return }
        clock += 1
        let turn = clock
        reads[part] = turn
        let content = try await fetch(source)
        if isLatest(part, turn, from: source) { show(content) }
    }

    private func isLatest(_ part: Part, _ turn: Int, from source: any SpaceSource) -> Bool {
        isAttached(source) && reads[part] == turn && writes[part, default: 0] == 0
    }

    // Changes to the same part reach the server in the order they were made.
    @discardableResult
    private func change(
        _ parts: Part..., with friend: SpacePerson? = nil, failing message: String? = nil,
        _ send: @escaping @MainActor (any SpaceSource) async throws -> Void,
        undo: @escaping @MainActor () -> Void = {}
    ) -> Task<Bool, Never>? {
        guard let source else { return nil }
        let earlier = parts.compactMap { changes[$0] }
        for part in parts {
            reads[part] = nil
            writes[part, default: 0] += 1
        }
        let sending = Task {
            for change in earlier { _ = await change.value }
            guard isAttached(source) else { return false }
            var failure: Error?
            do { try await send(source) } catch { failure = error }
            guard isAttached(source) else { return failure == nil }
            for part in parts { writes[part, default: 0] -= 1 }
            if let failure {
                undo()
                if let message { notice = Self.notReady(failure, friend) ?? message }
            }
            for part in parts { Task { try? await reload(part) } }
            return failure == nil
        }
        for part in parts { changes[part] = sending }
        return sending
    }

    private static func notReady(_ error: Error, _ friend: SpacePerson?) -> String? {
        guard case SpaceError.FriendNotReady = error, let friend else { return nil }
        return friendNotReady(friend.username)
    }

    static func friendNotReady(_ username: String) -> String {
        String(localized: "Ask @\(username) to open Space, then try again.")
    }

    private func load(_ part: Part) async {
        do {
            try await reload(part)
            failed.remove(part)
        } catch { failed.insert(part) }
    }

    private func show(_ page: SpacePage) {
        for post in page.posts {
            notePictures(of: post)
            commentCounts[post.id] = nil
        }
        newest = page.posts
        lay(page, over: &posts, &next, .feed)
        settle(.feed)
    }

    private func showOwn(_ page: SpacePage) {
        page.posts.forEach(notePictures)
        lay(page, over: &own, &ownNext, .own)
    }

    // A new first page keeps the older pages under it for as long as the two still meet.
    private func lay(
        _ page: SpacePage, over posts: inout [SpacePost], _ next: inout String?, _ part: Part
    ) {
        let last = page.posts.last?.id
        if paged.contains(part), let end = posts.lastIndex(where: { $0.id == last }) {
            posts = page.posts + posts[(end + 1)...]
        } else {
            posts = page.posts
            next = page.next
            paged.remove(part)
        }
    }

    // The feed's copy of a post can be older than this page.
    private func countComments(of page: SpacePage) {
        for post in page.posts { commentCounts[post.id] = post.comments }
    }

    private func show(_ thread: SpaceThread, with friendID: String) {
        let part = Part.messages(friendID: friendID)
        let known = messages(friendID)
        let first = thread.messages.first?.id
        if paged.contains(part), let start = known.firstIndex(where: { $0.id == first }) {
            conversations[friendID] = known[..<start] + thread.messages
        } else {
            conversations[friendID] = thread.messages
            earlier[friendID] = thread.earlier
            paged.remove(part)
        }
    }

    private func show(_ people: SpacePeople) {
        friends = people.friends.map(\.person)
        requests = people.requests
        sent = people.sent
        unreadIDs = Set(people.friends.filter(\.unread).map(\.person.id))
        lasts = people.friends.reduce(into: [:]) { $0[$1.person.id] = $1.last }
        let ids = widget.ids.intersection(friends.map(\.id))
        if ids != widget.ids { widget.ids = ids }
        settle(.people)
    }

    private func settle(_ part: Part) {
        let wasReady = phase == .ready
        known.insert(part)
        if known.isSuperset(of: [.feed, .people]) { phase = .ready }
        updateWidget(checksKept: part == .feed || !wasReady)
        followLink()
    }

    private func notePictures(of post: SpacePost) {
        for (id, aspect) in zip(post.images, post.aspects) { pictures.note(aspect, for: id) }
        for (id, hash) in zip(post.images, post.thumbHashes) {
            pictures.note(thumbHash: hash, for: id)
        }
    }

    // MARK: Me

    func show(_ person: SpacePerson) {
        me = person
        for index in posts.indices where posts[index].author.id == person.id {
            posts[index].author = person
        }
        for index in own.indices { own[index].author = person }
        discussions = discussions.mapValues { comments in
            comments.map { comment in
                var comment = comment
                if comment.author.id == person.id { comment.author = person }
                return comment
            }
        }
    }

    func showGuest() { show(guest) }

    // MARK: Posts

    func post(_ id: String) -> SpacePost? {
        posts.first { $0.id == id } ?? own.first { $0.id == id } ?? visits[id]
    }

    // The feed only holds what has been loaded of everyone's posts, so older ones come from `own`.
    var ownPosts: [SpacePost] {
        let listed = posts.filter(isMine)
        let ids = Set(listed.map(\.id))
        return (listed + own.filter { !ids.contains($0.id) })
            .filter { !$0.unavailable && !$0.images.isEmpty }
            .newestFirst
    }

    func loadOwnPosts() async { try? await reload(.own) }

    var hasMoreOwnPosts: Bool { ownNext != nil }

    func loadMoreOwnPosts() async {
        guard let source, let cursor = ownNext, let turn = reads[.own],
            paging.insert(.own).inserted
        else { return }
        defer { paging.remove(.own) }
        guard let page = try? await source.ownPosts(after: cursor),
            isLatest(.own, turn, from: source)
        else { return }
        let shown = Set(own.map(\.id))
        page.posts.forEach(notePictures)
        countComments(of: page)
        own += page.posts.filter { !shown.contains($0.id) }
        ownNext = page.next
        paged.insert(.own)
    }

    // Keeps a post that someone has open, also when a refresh drops it from the feed.
    func visit(_ postID: String) { visits[postID] = post(postID) }

    // A quoted post can be older than anything the feed has loaded.
    func fetchPost(_ postID: String, by authorID: String) async throws {
        guard let source, !posts.contains(where: { $0.id == postID }) else { return }
        clock += 1
        let turn = clock
        do {
            let post = try await source.post(postID, by: authorID)
            guard isAttached(source), likes[postID] == nil, touched[postID, default: 0] < turn
            else { return }
            notePictures(of: post)
            commentCounts[postID] = nil
            visits[postID] = post
            if let i = own.firstIndex(where: { $0.id == postID }) { own[i] = post }
        } catch SpaceError.NotFound {
            guard isAttached(source) else { return }
            visits[postID] = nil
            own.removeAll { $0.id == postID }
        }
    }

    // An answer that was asked for before this knows nothing of it.
    private func touch(_ postID: String) {
        clock += 1
        touched[postID] = clock
    }

    func saveVideo(_ picture: String) async -> URL? {
        guard let source else { return nil }
        do {
            let file = try SpaceVideos.newFile()
            try await source.saveVideo(picture, to: file)
            return file
        } catch {
            if isAttached(source) { notice = String(localized: "Couldn't load the video.") }
            return nil
        }
    }

    @discardableResult
    func toggleLike(_ postID: String) -> Task<Bool, Never>? {
        guard let post = post(postID), post.author.id != me.id, !post.unavailable else {
            return nil
        }
        let liked = !post.liked
        setLiked(postID, liked)
        guard source != nil else { return nil }
        likes[postID, default: LikeTaps(liked: post.liked)].pending += 1
        touch(postID)
        return change(.feed, failing: String(localized: "Couldn't save your like.")) { [self] in
            try await $0.like(post, liked)
            likes[postID]?.liked = liked
            _ = endLike(postID)
        } undo: { [self] in
            if let agreed = endLike(postID) { setLiked(postID, agreed) }
        }
    }

    private func endLike(_ postID: String) -> Bool? {
        touch(postID)
        likes[postID]?.pending -= 1
        guard let taps = likes[postID], taps.pending == 0 else { return nil }
        likes[postID] = nil
        return taps.liked
    }

    private func setLiked(_ postID: String, _ liked: Bool) {
        if let i = posts.firstIndex(where: { $0.id == postID }) { posts[i].setLiked(liked) }
        visits[postID]?.setLiked(liked)
    }

    func publish(
        _ photos: [SpaceUpload], _ caption: String, request: String
    ) async throws -> String {
        var answer = Result<SpacePost, Error>.failure(SpaceError.SignedOut)
        let change = change(.feed, .own) { [self] source in
            do {
                answer = .success(try await source.publish(photos, caption, request: request))
            } catch { answer = .failure(error) }
            let post = try answer.get()
            guard isAttached(source) else { return }
            notePictures(of: post)
            // A retry can bring back a post that a refresh has already shown.
            posts.removeAll { $0.id == post.id }
            posts.insert(post, at: 0)
            own.removeAll { $0.id == post.id }
            own.insert(post, at: 0)
        }
        _ = await change?.value
        return try answer.get().id
    }

    @discardableResult
    func removePost(_ postID: String) -> Task<Bool, Never>? {
        guard let post = post(postID), isMine(post) else { return nil }
        let isListed = posts.contains(where: { $0.id == postID })
        let isOwn = own.contains(where: { $0.id == postID })
        posts.removeAll { $0.id == postID }
        own.removeAll { $0.id == postID }
        visits[postID] = nil
        touch(postID)
        let discussion = discussions.removeValue(forKey: postID)
        return change(.feed, .own, failing: String(localized: "Couldn't delete the post.")) {
            try await $0.delete(postID)
        } undo: { [self] in
            if isListed { posts = (posts + [post]).newestFirst }
            if isOwn { own = (own + [post]).newestFirst }
            discussions[postID] = discussion
        }
    }

    // MARK: Comments

    func comments(_ postID: String) -> [SpaceComment] {
        discussions[postID] ?? []
    }

    func commentCount(_ post: SpacePost) -> Int { commentCounts[post.id] ?? post.comments }

    func commentsFailed(_ postID: String) -> Bool {
        discussions[postID] == nil && failed.contains(.comments(postID: postID))
    }

    func loadComments(_ postID: String) async { await load(.comments(postID: postID)) }

    @discardableResult
    func addComment(_ postID: String, _ text: String) -> Task<Bool, Never>? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let post = post(postID), !post.unavailable else { return nil }
        let before = discussions[postID]
        let count = commentCount(post)
        let comment = SpaceComment(
            id: UUID().uuidString, author: me, text: text, isSending: true, canDelete: true)
        discussions[postID, default: []].append(comment)
        commentCounts[postID] = count + 1
        touch(postID)
        return change(
            .comments(postID: postID), failing: String(localized: "Couldn't post your comment.")
        ) { [self] source in
            do {
                try await source.comment(on: post, id: comment.id, text: text)
            } catch {
                let now = try await source.comments(on: post)
                guard now.contains(where: { $0.id == comment.id }) else { throw error }
            }
            if let i = discussions[postID]?.firstIndex(where: { $0.id == comment.id }) {
                discussions[postID]?[i].isSending = false
            }
        } undo: { [self] in
            discussions[postID]?.removeAll { $0.id == comment.id }
            if before == nil, comments(postID).isEmpty { discussions[postID] = nil }
            commentCounts[postID] = count
            giveBack(text, to: .comment(postID: postID))
        }
    }

    @discardableResult
    func deleteComment(_ commentID: String, on postID: String) -> Task<Bool, Never>? {
        guard let i = discussions[postID]?.firstIndex(where: { $0.id == commentID }),
            let comment = discussions[postID]?.remove(at: i), let post = post(postID)
        else { return nil }
        let count = commentCount(post)
        commentCounts[postID] = count - 1
        touch(postID)
        return change(
            .comments(postID: postID), failing: String(localized: "Couldn't delete the comment.")
        ) {
            try await $0.deleteComment(commentID, on: postID)
        } undo: { [self] in
            discussions[postID, default: []].insert(comment, at: min(i, comments(postID).count))
            commentCounts[postID] = count
        }
    }

    // MARK: Messages

    func messages(_ friendID: String) -> [SpaceMessage] {
        conversations[friendID] ?? []
    }

    func messagesFailed(_ friendID: String) -> Bool {
        conversations[friendID] == nil && failed.contains(.messages(friendID: friendID))
    }

    func isLoadingMessages(_ friendID: String) -> Bool {
        conversations[friendID] == nil && !messagesFailed(friendID)
    }

    func loadMessages(_ friendID: String) async { await load(.messages(friendID: friendID)) }

    func hasEarlier(_ friendID: String) -> Bool { earlier[friendID] != nil }

    func loadEarlier(_ friendID: String) async {
        let part = Part.messages(friendID: friendID)
        guard let source, let cursor = earlier[friendID], paging.insert(part).inserted else {
            return
        }
        defer { paging.remove(part) }
        guard let thread = try? await source.messages(with: friendID, before: cursor),
            isAttached(source), earlier[friendID] == cursor
        else { return }
        conversations[friendID] = thread.messages + messages(friendID)
        earlier[friendID] = thread.earlier
        paged.insert(part)
    }

    func followMessages(_ friendID: String) async {
        while source != nil, !Task.isCancelled {
            await loadMessages(friendID)
            try? await Task.sleep(for: .seconds(10))
        }
    }

    func last(_ friendID: String) -> SpaceLast? { lasts[friendID] }

    func quotedPost(_ quote: SpaceQuote) -> SpacePost? {
        guard let post = post(quote.postID), !post.unavailable,
            post.images.indices.contains(quote.index)
        else { return nil }
        return post
    }

    func quotedPicture(_ quote: SpaceQuote) -> String? {
        quote.picture
    }

    @discardableResult
    func send(_ friendID: String, _ text: String, _ quote: SpaceQuote?) -> Task<Bool, Never>? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, friend(friendID) != nil else { return nil }
        if let quote, quotedPost(quote)?.author.id != friendID { return nil }
        let message = SpaceMessage(id: UUID().uuidString, mine: true, text: text, quote: quote)
        let wasLoaded = conversations[friendID] != nil
        let last = lasts[friendID]
        append(message, to: friendID)
        return change(
            .messages(friendID: friendID), with: friend(friendID),
            failing: String(localized: "Couldn't send your message.")
        ) { [self] source in
            let sent = try await source.send(text, to: friendID, quoting: quote)
            if let i = conversations[friendID]?.firstIndex(where: { $0.id == message.id }) {
                conversations[friendID]?[i] = sent
            }
        } undo: { [self] in
            conversations[friendID]?.removeAll { $0.id == message.id }
            if !wasLoaded, messages(friendID).isEmpty { conversations[friendID] = nil }
            lasts[friendID] = last
            let draft: Draft =
                quote.map { .reply(postID: $0.postID) } ?? .message(friendID: friendID)
            giveBack(text, to: draft)
        }
    }

    private func append(_ message: SpaceMessage, to friendID: String) {
        conversations[friendID, default: []].append(message)
        lasts[friendID] = SpaceLast(message)
    }

    @discardableResult
    func toggleHeart(_ messageID: String, from friendID: String) -> Task<Bool, Never>? {
        guard let message = messages(friendID).first(where: { $0.id == messageID }), !message.mine
        else { return nil }
        let loved = !message.loved
        let last =
            loved
            ? SpaceLast(text: message.text, mine: true, isHeart: true)
            : messages(friendID).last.map(SpaceLast.init)
        if source != nil {
            var taps = hearts[friendID] ?? HeartTaps(last: lasts[friendID])
            taps.pending += 1
            taps.loved[messageID] = taps.loved[messageID] ?? message.loved
            hearts[friendID] = taps
        }
        setLoved(messageID, from: friendID, loved)
        lasts[friendID] = last
        return change(
            .messages(friendID: friendID), .people, with: friend(friendID),
            failing: String(localized: "Couldn't save your heart.")
        ) { [self] in
            try await $0.love(messageID, loved)
            hearts[friendID]?.loved[messageID] = loved
            hearts[friendID]?.last = last
            _ = endHeart(friendID)
        } undo: { [self] in
            guard let taps = endHeart(friendID) else { return }
            for (id, loved) in taps.loved { setLoved(id, from: friendID, loved) }
            lasts[friendID] = taps.last
        }
    }

    private func endHeart(_ friendID: String) -> HeartTaps? {
        hearts[friendID]?.pending -= 1
        guard let taps = hearts[friendID], taps.pending == 0 else { return nil }
        hearts[friendID] = nil
        return taps
    }

    private func setLoved(_ messageID: String, from friendID: String, _ loved: Bool) {
        guard let i = conversations[friendID]?.firstIndex(where: { $0.id == messageID }) else {
            return
        }
        conversations[friendID]?[i].loved = loved
    }

    @discardableResult
    func poke(_ friendID: String) -> Task<Bool, Never>? {
        guard let friend = friend(friendID) else { return nil }
        return change(failing: String(localized: "Couldn't poke \(plainName(friend)).")) {
            try await $0.poke(friendID)
        }
    }

    @discardableResult
    func markRead(_ friendID: String) -> Task<Bool, Never>? {
        unreadIDs.remove(friendID)
        return change(.people) { try await $0.markRead(friendID) }
    }

    func takeUnsent(_ draft: Draft) -> String? { unsent.removeValue(forKey: draft) }

    func keep(_ text: String, as draft: Draft) {
        // When a sign-in ends, its screens go after `detach`, and what they held is not for the
        // next person.
        guard source != nil,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        unsent[draft] = text
    }

    // Something newer can already be waiting there.
    private func giveBack(_ text: String, to draft: Draft) {
        unsent[draft] = unsent[draft].map { text + "\n" + $0 } ?? text
    }

    // MARK: Friends

    @discardableResult
    func accept(_ requestID: String) -> Task<Bool, Never>? {
        guard let i = requests.firstIndex(where: { $0.id == requestID }) else { return nil }
        let request = requests.remove(at: i)
        friends.insert(request.person, at: 0)
        return change(
            .people, .feed, with: request.person,
            failing: String(localized: "Couldn't accept the request.")
        ) {
            try await $0.accept(requestID)
        } undo: { [self] in
            friends.removeAll { $0.id == request.person.id }
            requests.insert(request, at: min(i, requests.count))
        }
    }

    @discardableResult
    func decline(_ requestID: String) -> Task<Bool, Never>? {
        guard let i = requests.firstIndex(where: { $0.id == requestID }) else { return nil }
        let request = requests.remove(at: i)
        return change(.people, failing: String(localized: "Couldn't decline the request.")) {
            try await $0.removeRequest(requestID)
        } undo: { [self] in
            requests.insert(request, at: min(i, requests.count))
        }
    }

    @discardableResult
    func cancel(_ requestID: String) -> Task<Bool, Never>? {
        guard let i = sent.firstIndex(where: { $0.id == requestID }) else { return nil }
        let request = sent.remove(at: i)
        return change(.people, failing: String(localized: "Couldn't cancel the request.")) {
            try await $0.removeRequest(requestID)
        } undo: { [self] in
            sent.insert(request, at: min(i, sent.count))
        }
    }

    func addFriend(_ username: String) async throws -> FriendState {
        guard let source else { throw SpaceError.SignedOut }
        let state = try await source.addFriend(username)
        Task { try? await refresh() }
        return state
    }

    @discardableResult
    func unfriend(_ friendID: String) -> Task<Bool, Never>? {
        guard let i = friends.firstIndex(where: { $0.id == friendID }) else { return nil }
        let message = String(localized: "Couldn't remove \(plainName(friends[i])).")
        let friend = friends.remove(at: i)
        let removed = posts.filter { $0.author.id == friendID }
        let conversation = conversations.removeValue(forKey: friendID)
        posts.removeAll { $0.author.id == friendID }
        visits = visits.filter { $0.value.author.id != friendID }
        updateWidget()
        return change(.people, .feed, failing: message) {
            try await $0.unfriend(friendID)
        } undo: { [self] in
            friends.insert(friend, at: min(i, friends.count))
            conversations[friendID] = conversation
            posts = (posts + removed).newestFirst
            updateWidget()
        }
    }

    // MARK: Widget

    var widgetIDs: Set<String> { widget.ids }
    var widgetPost: SpacePost? { widget.post(in: newest, friends: friends) }

    func previewPost(_ ids: Set<String>) -> SpacePost? {
        var preview = widget
        preview.ids = ids
        let kept = [kept].compactMap(\.self).filter { $0.id == widget.record?.published.postID }
        return preview.post(in: newest + kept, friends: friends)
    }

    func finishWidget() async { await widgetUpdate?.value }

    func finishLink() async { await linkFetch?.value }

    func forgetWidget() { widget = WidgetSettings(ids: []) }

    func saveWidget(_ ids: Set<String>) {
        widget.ids = ids.intersection(friends.map(\.id))
        updateWidget()
    }

    private func updateWidget(checksKept: Bool = true) {
        guard phase == .ready else { return }
        guard !widget.ids.isEmpty else { return revokeWidget() }
        if !hasReadFeed, let shown = widget.record?.published, isChosen(shown) { return }
        if let post = widgetPost { return renewWidget(with: post) }
        guard let source, let shown = widget.record?.published, isChosen(shown),
            let postID = shown.postID, let authorID = shown.authorID
        else { return renewWidget(with: nil) }
        // Newer posts by others can push it off the first page. It stays for as long as it exists.
        guard checksKept else { return }
        widgetUpdate?.cancel()
        widgetUpdate = Task {
            var post: SpacePost?
            do {
                post = try await source.post(postID, by: authorID)
            } catch SpaceError.NotFound {
            } catch { return }
            guard !Task.isCancelled else { return }
            if post?.unavailable == true || post?.images.isEmpty == true { post = nil }
            if let post { notePictures(of: post) }
            kept = post
            let next = widgetRecord(of: post)
            if isDue(next, after: wanted) { await publish(next, with: post) }
        }
    }

    private func renewWidget(with post: SpacePost?) {
        let next = widgetRecord(of: post)
        guard isDue(next, after: wanted) else { return }
        widgetUpdate?.cancel()
        wanted = next
        widgetUpdate = Task { await publish(next, with: post) }
    }

    private func isDue(_ next: WidgetSettings.Record, after last: WidgetSettings.Record?) -> Bool {
        guard let last else { return true }
        return next.published != last.published
            || next.at.timeIntervalSince(last.at) > 6 * 60 * 60
    }

    private func publish(_ next: WidgetSettings.Record, with post: SpacePost?) async {
        var next = next
        var files: [String: Data] = [:]
        var isShort = false
        if let post {
            let row = post.images.prefix(WidgetPost.limit)
            // A page has to stand for the same picture as in the post, so one that fails to load
            // also ends the row.
            for image in row {
                guard let jpeg = try? await pictures.jpeg(image, edge: 1100) else { break }
                files[WidgetPost.photo(files.count)] = jpeg
            }
            isShort = files.count < row.count
            next.published.content.post?.videos.removeSubrange(files.count...)
            if !files.isEmpty, !post.author.avatar.isEmpty {
                files[WidgetPost.face] = try? await pictures.jpeg(post.author.avatar, edge: 96)
            }
        }
        guard !Task.isCancelled else { return }
        if post != nil, files.isEmpty {
            // The photo that is up is better than none, unless its friend was taken off.
            if let shown = widget.record, isChosen(shown.published) { return wanted = shown }
            next = widgetRecord(of: nil)
        } else if isShort, let shown = widget.record, !isDue(next, after: shown) {
            return wanted = shown
        }
        let expires = next.at + 24 * 60 * 60
        guard
            (try? store.snapshots.publish(
                next.published.content, files: files, expires: expires)) != nil
        else {
            return wanted = widget.record
        }
        wanted = next
        widget.record = next
        WidgetCenter.shared.reloadTimelines(ofKind: FriendWidget.kind)
    }

    private func isChosen(_ shown: WidgetSettings.Published) -> Bool {
        shown.authorID.map { widget.ids.contains($0) && friend($0) != nil } ?? false
    }

    private func widgetRecord(of post: SpacePost?) -> WidgetSettings.Record {
        WidgetSettings.Record(
            published: WidgetSettings.Published(
                postID: post?.id, authorID: post?.author.id, avatar: post?.author.avatar,
                content: WidgetContent(post: post.map(widgetCopy))),
            at: now())
    }

    func widgetCopy(_ post: SpacePost) -> WidgetPost {
        let shown = wanted?.published
        let known = shown?.postID == post.id ? shown?.content.post?.tap : nil
        return WidgetPost(
            tap: known ?? UUID(), name: post.author.name, username: post.author.username,
            initial: post.author.initial, isNamesake: isNamesake(post.author),
            createdAt: post.createdAt,
            videos: post.images.prefix(WidgetPost.limit).map(post.videos.contains))
    }

    private func revokeWidget() {
        widgetUpdate?.cancel()
        wanted = nil
        guard widget.record != nil || store.snapshots.isPublished else { return }
        widget.record = nil
        try? store.snapshots.revoke()
        WidgetCenter.shared.reloadTimelines(ofKind: FriendWidget.kind)
    }

    func open(_ url: URL) {
        if url == FriendWidget.settingsLink {
            link = .widgetSettings
        } else if let shown = widget.record?.published, let postID = shown.postID,
            let post = shown.content.post,
            let page = post.videos.indices.first(where: { url == post.link(to: $0) })
        {
            link = .post(PostLink(postID: postID, page: page), authorID: shown.authorID)
        }
        followLink()
    }

    private func followLink() {
        guard phase == .ready, let link else { return }
        self.link = nil
        switch link {
        case .post(let tapped, let authorID):
            guard post(tapped.postID) == nil, let authorID else { return deepLinkPost = tapped }
            linkFetch = Task {
                do { try await fetchPost(tapped.postID, by: authorID) } catch {
                    if !Task.isCancelled { notice = SpaceRuntime.message(error) }
                    return
                }
                if !Task.isCancelled { deepLinkPost = tapped }
            }
        case .widgetSettings: deepLinkSettings = true
        }
    }
}

extension [SpacePost] {
    fileprivate var newestFirst: Self { sorted { $0.createdAt > $1.createdAt } }
}

extension SpaceLast {
    init(_ message: SpaceMessage) {
        self.init(text: message.text, mine: message.mine)
    }
}
