import Foundation
import Observation

@MainActor
@Observable
final class SpaceModel {
    enum Phase { case opening, unreachable, ready }

    enum Draft: Hashable {
        case comment(postID: Int64)
        case reply(postID: Int64)
        case message(friendID: String)
    }

    enum PostCheckResult {
        case found(Post)
        case unavailable
        case offline
    }

    struct PostLink: Equatable, Identifiable {
        let postID: Int64
        let page: Int
        var id: Int64 { postID }
    }

    private struct PostPages {
        var posts: [Post] = []
        var next: String?
        var isPaged = false

        mutating func lay(_ page: Feed) {
            let last = page.posts.last?.id
            if isPaged, page.next != nil, let end = posts.lastIndex(where: { $0.id == last }) {
                posts = page.posts + posts[(end + 1)...]
            } else {
                posts = page.posts
                next = page.next
                isPaged = false
            }
        }

        mutating func append(_ page: Feed) {
            let shown = Set(posts.map(\.id))
            posts += page.posts.filter { !shown.contains($0.id) }
            next = page.next
            isPaged = true
        }

        mutating func clear() {
            posts = []
            next = nil
            isPaged = false
        }
    }

    private enum Link {
        case post(PostLink, authorID: String?)
        case widgetSettings
    }

    private enum Part: Hashable {
        case feed, people, own, chatSummaries
        case comments(Int64)
        case messages(String)
        case readReceipt(String)
        case earlier(String)
    }

    private enum ThreadState {
        case current, awaitingReceiptSummary, awaitingSendSummary, requiresReload
    }

    private static let guest = Person(id: "", username: "", name: nil, picture: nil)

    private(set) var me = guest
    let pictures = SpacePictures()
    private(set) var phase = Phase.opening
    private(set) var friends: [Friend] = []
    private(set) var requests: [FriendRequest] = []
    private(set) var sent: [FriendRequest] = []
    private var feed = PostPages()
    private var own = PostPages()
    private var newest: [Post] = []
    private var visits: [Int64: Post] = [:]
    private(set) var unsent: [Draft: String] = [:]
    var notice: String?
    var deepLinkPost: PostLink?
    var deepLinkSettings = false
    var pendingPush: SpacePushTap?

    var posts: [Post] { feed.posts }
    private var discussions: [Int64: [Comment]] = [:]
    private var sendingComments: Set<String> = []
    private var conversations: [String: Conversation] = [:]
    private var failed: Set<Part> = []
    private(set) var hasReadFeed = false
    private let widgetSync = SpaceWidgetSync()

    @ObservationIgnored private var login: SpaceLogin?
    @ObservationIgnored private weak var runtime: SpaceRuntime?
    @ObservationIgnored private var reads: [Part: Int] = [:]
    @ObservationIgnored private var writes: [Part: Int] = [:]
    @ObservationIgnored private var settledDuringRead: Set<Part> = []
    @ObservationIgnored private var changes: [Part: Task<Bool, Never>] = [:]
    @ObservationIgnored private var clock = 0
    @ObservationIgnored private var known: Set<Part> = []
    @ObservationIgnored private var threadState: [String: ThreadState] = [:]
    @ObservationIgnored private var paging: Set<Part> = []
    @ObservationIgnored private var link: URL?
    @ObservationIgnored private var linkFetch: Task<Void, Never>?
    private struct WantedReaction: Equatable {
        var emoji: String?
        var settled: String? = nil
    }

    private struct CommentReactionKey: Hashable {
        let commentID: String
        let actorID: String
    }

    private struct DeletingComment {
        let postID: Int64
        var comment: Comment
    }

    @ObservationIgnored private var wantedLikes: [Int64: Bool] = [:]
    @ObservationIgnored private var wantedReactions: [String: WantedReaction] = [:]
    @ObservationIgnored private var wantedCommentReactions: [String: WantedReaction] = [:]
    @ObservationIgnored private var removingCommentReactions:
        [CommentReactionKey: CommentReaction] = [:]
    @ObservationIgnored private var deletingComments: [String: DeletingComment] = [:]

    var hasMore: Bool { feed.next != nil }
    var feedFailed: Bool { failed.contains(.feed) }
    var ownFailed: Bool { failed.contains(.own) }
    var hasMoreOwnPosts: Bool { own.next != nil }
    func earlierFailed(_ friendID: String) -> Bool { failed.contains(.earlier(friendID)) }
    var unreadCount: Int { friends.count { $0.unread } }
    var widgetIDs: Set<String> { widgetSync.ids }

    func attach(_ login: SpaceLogin, as person: Person, runtime: SpaceRuntime) async {
        self.login = login
        self.runtime = runtime
        self.me = person
        pictures.attach { [weak self] id in
            guard let self else { throw CancellationError() }
            return try await self.call { try await $0.picture(id: id) }
        }
        SpaceVideos.removeAll()
        if let cached = await Task.detached(operation: { login.cachedFeed() }).value,
            self.login === login
        {
            showFeed(Feed(posts: cached, next: nil))
        }
        if let people = await Task.detached(operation: { login.cachedPeople() }).value,
            self.login === login
        {
            showPeople(people)
        }
        if let cached = await Task.detached(operation: { login.cachedOwnPosts() }).value,
            self.login === login
        {
            showOwn(Feed(posts: cached, next: nil))
        }
    }

    func detach() {
        login = nil
        runtime = nil
        pictures.attach(nil)
        SpaceVideos.removeAll()
        me = Self.guest
        friends = []
        requests = []
        sent = []
        feed.clear()
        own.clear()
        newest = []
        visits = [:]
        unsent = [:]
        notice = nil
        deepLinkPost = nil
        deepLinkSettings = false
        pendingPush = nil
        discussions = [:]
        sendingComments = []
        conversations = [:]
        failed = []
        hasReadFeed = false
        reads = [:]
        writes = [:]
        settledDuringRead = []
        changes = [:]
        known = []
        threadState = [:]
        paging = []
        wantedLikes = [:]
        wantedReactions = [:]
        wantedCommentReactions = [:]
        removingCommentReactions = [:]
        deletingComments = [:]
        link = nil
        linkFetch?.cancel()
        phase = .opening
        widgetSync.revoke()
    }

    func refresh() async throws {
        guard let login else { return }
        if phase == .unreachable { phase = .opening }
        do {
            async let feed: Void = reload(.feed)
            async let people: Void = reload(.people)
            _ = try await (feed, people)
            if self.login === login { pictures.retry() }
        } catch {
            if self.login === login, phase == .opening { phase = .unreachable }
            throw error
        }
    }

    func pullToRefresh() async {
        do { try await refresh() } catch {
            guard login != nil else { return }
            notice =
                if case SpaceError.Network = error {
                    Strings.offlineShowingSaved
                } else { SpaceRuntime.message(error) }
        }
    }

    func loadMore() async {
        guard let login, paging.insert(.feed).inserted else { return }
        defer { paging.remove(.feed) }
        failed.remove(.feed)
        while let cursor = feed.next {
            guard let page = try? await call({ try await $0.feed(cursor: cursor) }) else {
                if self.login === login { failed.insert(.feed) }
                return
            }
            guard self.login === login else { return }
            guard feed.next == cursor else { continue }
            page.posts.forEach(notePictures)
            feed.append(Feed(posts: page.posts.map(settled), next: page.next))
            return
        }
    }

    func loadEarlierPosts() async {
        if hasMore { await loadMore() } else { try? await refresh() }
    }

    func markFeedSeen() {
        guard let login else { return }
        Task.detached { login.markFeedSeen() }
    }

    private func call<T>(_ work: (SpaceLogin) async throws -> T) async throws -> T {
        guard let login, let runtime else { throw SpaceError.SignedOut }
        return try await runtime.call(login, work)
    }

    private func reload(_ part: Part) async throws {
        switch part {
        case .feed:
            do {
                try await read(part) {
                    try await $0.feed(cursor: nil)
                } show: {
                    hasReadFeed = true
                    failed.remove(part)
                    showFeed($0)
                }
            } catch {
                failed.insert(part)
                throw error
            }
        case .own:
            try await read(part) {
                try await $0.ownPosts(cursor: nil)
            } show: {
                failed.remove(part)
                showOwn($0)
            }
        case .people, .chatSummaries:
            settledDuringRead.removeAll()
            try await read(.people) {
                try await $0.people()
            } show: {
                reconcileThreads(with: $0)
                showPeople($0)
            } onFailure: {
                reconcileThreads(with: nil)
            }
        case .comments(let postID):
            guard let post = post(postID) else { return }
            try await read(part) {
                try await $0.comments(author: post.author.id, post: postID)
            } show: {
                discussions[postID] =
                    $0.filter { deletingComments[$0.id] == nil }.map(settledComment)
            }
        case .messages(let friendID):
            _ = try await fetchMessages(friendID)
        case .earlier, .readReceipt: break
        }
    }

    private func read<Content>(
        _ part: Part, _ fetch: @MainActor (SpaceLogin) async throws -> Content,
        show: (Content) -> Void, onFailure: () -> Void = {}
    ) async throws {
        guard let login else { return }
        clock += 1
        let turn = clock
        reads[part] = turn
        func current() -> Bool {
            self.login === login && reads[part] == turn && writes[part, default: 0] == 0
        }
        let content: Content
        do { content = try await call(fetch) } catch {
            if current() { onFailure() }
            throw error
        }
        if current() { show(content) }
    }

    private static func notReady(_ error: Error, _ person: Person?) -> String? {
        guard case SpaceError.FriendNotReady = error, let person else { return nil }
        return Strings.friendNotReady(person.username)
    }

    private func load(_ part: Part) async {
        do {
            try await reload(part)
            failed.remove(part)
        } catch { failed.insert(part) }
    }

    private func settled(_ post: Post) -> Post {
        guard let liked = wantedLikes[post.id], liked != post.liked else { return post }
        var copy = post
        copy.setLiked(liked)
        return copy
    }

    private func showFeed(_ page: Feed) {
        page.posts.forEach(notePictures)
        let settledPosts = page.posts.map(settled)
        newest = settledPosts
        feed.lay(Feed(posts: settledPosts, next: page.next))
        settle(.feed)
    }

    private func showOwn(_ page: Feed) {
        page.posts.forEach(notePictures)
        own.lay(page)
    }

    private func fetchMessages(_ friendID: String) async throws -> Bool {
        if threadState[friendID] == .current { threadState[friendID] = nil }
        var applied = false
        try await read(.messages(friendID)) {
            try await $0.messages(friend: friendID, before: nil)
        } show: {
            guard friend(friendID) != nil else { return }
            showThread($0, with: friendID)
            applied = true
        }
        return applied
    }

    private func showThread(_ thread: Messages, with friendID: String) {
        let incoming = thread.messages.map { message -> Message in
            guard let wanted = wantedReactions[message.id] else {
                return message
            }
            var copy = message
            copy.reaction = wanted.emoji
            return copy
        }
        conversations[friendID, default: Conversation()].show(incoming, before: thread.earlier)
        let state = threadState[friendID]
        if state == nil || state == .awaitingSendSummary { threadState[friendID] = .current }
    }

    private func changed(_ part: Part) -> Bool {
        writes[part, default: 0] > 0 || settledDuringRead.contains(part)
    }

    private func reconcileThreads(with people: People?) {
        for (id, state) in threadState where state != .current {
            if changed(.messages(id)) || changed(.readReceipt(id)) { continue }
            threadState[id] = nil
            if let people {
                guard let friend = people.friends.first(where: { $0.id == id }),
                    let thread = conversations[id]
                else { continue }
                if state != .requiresReload, !thread.needsReload(friend.chat) {
                    threadState[id] = .current
                    continue
                }
            } else if state == .awaitingReceiptSummary {
                continue
            }
            scheduleReload(.messages(id))
        }
    }

    private func scheduleReload(_ part: Part) {
        Task { [login] in
            guard self.login === login else { return }
            try? await reload(part)
        }
    }

    func cancelReceiptCheck(_ id: String) {
        if threadState[id] == .awaitingReceiptSummary { threadState[id] = nil }
    }

    private func showPeople(_ people: People) {
        let allowed = Set(people.friends.map(\.id)).union([me.id])
        let removedFriends = friends.filter { !allowed.contains($0.id) }
        for friend in removedFriends { threadState[friend.id] = nil }
        var incoming = people.friends
        if changed(.chatSummaries) {
            for i in incoming.indices {
                let id = incoming[i].id
                if changed(.messages(id)) { incoming[i].last = last(id) }
                if changed(.readReceipt(id)), let previous = friends.first(where: { $0.id == id }) {
                    incoming[i].unread = previous.unread
                }
            }
        }
        friends = incoming
        requests = people.requests
        sent = people.sent
        feed.posts.removeAll { !allowed.contains($0.author.id) }
        visits = visits.filter { allowed.contains($0.value.author.id) }
        if !removedFriends.isEmpty { pictures.evictDecoded() }
        runtime?.syncPushContacts(people.friends)
        widgetSync.prune(to: friends)
        settle(.people)
    }

    private func settle(_ part: Part) {
        let wasReady = phase == .ready
        known.insert(part)
        if known.isSuperset(of: [.feed, .people]) { phase = .ready }
        syncWidget(checksKept: part == .feed || !wasReady)
        followLink()
    }

    private func notePictures(of post: Post) {
        for photo in post.photos {
            pictures.note(photo.aspect, for: photo.picture)
            pictures.note(thumbHash: photo.thumbHash, for: photo.picture)
        }
    }

    func show(_ person: Person) {
        me = person
        for i in feed.posts.indices where feed.posts[i].author.id == person.id {
            feed.posts[i].author = person
        }
        for i in own.posts.indices { own.posts[i].author = person }
        for id in discussions.keys { discussions[id]?.update(person) }
    }

    func post(_ id: Int64) -> Post? {
        feed.posts.first { $0.id == id } ?? own.posts.first { $0.id == id } ?? visits[id]
    }

    var ownPosts: [Post] {
        let listed = feed.posts.filter { $0.author.id == me.id }
        let ids = Set(listed.map(\.id))
        return (listed + own.posts.filter { !ids.contains($0.id) }).filter(\.isShowable).newestFirst
    }

    func loadOwnPosts() async { await load(.own) }

    func loadMoreOwnPosts() async {
        guard let login, let cursor = own.next, let turn = reads[.own],
            paging.insert(.own).inserted
        else { return }
        defer { paging.remove(.own) }
        failed.remove(.own)
        do {
            let page = try await call { try await $0.ownPosts(cursor: cursor) }
            guard self.login === login, reads[.own] == turn, writes[.own, default: 0] == 0 else {
                return
            }
            page.posts.forEach(notePictures)
            own.append(page)
        } catch {
            if self.login === login { failed.insert(.own) }
        }
    }

    func visit(_ postID: Int64) { visits[postID] = post(postID) }

    func verifyPost(_ postID: Int64, by authorID: String) async -> PostCheckResult {
        guard let login else { return .offline }
        do {
            let loaded = settled(
                try await call { try await $0.post(author: authorID, post: postID) })
            guard self.login === login else { return .offline }
            notePictures(of: loaded)
            visits[postID] = loaded
            if let i = own.posts.firstIndex(where: { $0.id == postID }) { own.posts[i] = loaded }
            if let i = feed.posts.firstIndex(where: { $0.id == postID }) { feed.posts[i] = loaded }
            return .found(loaded)
        } catch SpaceError.NotFound {
            guard self.login === login else { return .offline }
            visits[postID] = nil
            own.posts.removeAll { $0.id == postID }
            feed.posts.removeAll { $0.id == postID }
            return .unavailable
        } catch {
            return .offline
        }
    }

    func refreshPeopleNow() async {
        try? await reload(.people)
    }

    func openPush(_ tap: SpacePushTap) {
        pendingPush = tap
    }

    func refreshForPush(_ event: PushEvent) {
        guard let login else { return }
        Task {
            guard self.login === login else { return }
            switch event.refresh {
            case .messages:
                if writes[.readReceipt(event.actorSpaceId), default: 0] == 0 {
                    threadState[event.actorSpaceId] = nil
                }
                try? await reload(.people)
                guard self.login === login else { return }
                try? await reload(.messages(event.actorSpaceId))
            case .post:
                if let postID = event.postId, let authorID = event.postSpaceId {
                    _ = await verifyPost(postID, by: authorID)
                } else {
                    try? await refresh()
                }
            case .comments:
                if let postID = event.postId {
                    try? await reload(.comments(postID))
                }
            case .people:
                try? await reload(.people)
            case .feed:
                try? await refresh()
            }
        }
    }

    func fetchPost(_ postID: Int64, by authorID: String) async throws {
        guard let login, post(postID) == nil else { return }
        do {
            let loaded = settled(
                try await call { try await $0.post(author: authorID, post: postID) })
            guard self.login === login, !Task.isCancelled else { return }
            notePictures(of: loaded)
            visits[postID] = loaded
            if let i = own.posts.firstIndex(where: { $0.id == postID }) { own.posts[i] = loaded }
        } catch SpaceError.NotFound {
            guard self.login === login else { return }
            visits[postID] = nil
            own.posts.removeAll { $0.id == postID }
        }
    }

    func saveVideo(_ picture: String) async -> URL? {
        guard let login else { return nil }
        do {
            let file = try SpaceVideos.newFile()
            try await call { try await $0.saveVideo(picture: picture, path: file.path) }
            return file
        } catch {
            if self.login === login { notice = Strings.couldntLoadVideo }
            return nil
        }
    }

    @discardableResult
    func toggleLike(_ postID: Int64) -> Task<Bool, Never>? {
        guard let post = post(postID), post.author.id != me.id, post.readable else { return nil }
        let from = post.liked
        let next = !from
        setLiked(postID, next)
        let alreadyPending = wantedLikes[postID] != nil
        wantedLikes[postID] = next
        guard !alreadyPending, login != nil else { return nil }
        var settled = from
        return mutateParts([.feed], failing: Strings.couldntSaveLike) { [self] login in
            while let target = self.wantedLikes[postID], target != settled {
                try await login.like(author: post.author.id, post: postID, like: target)
                settled = target
            }
            self.wantedLikes[postID] = nil
        } undo: { [self] in
            self.wantedLikes[postID] = nil
            self.setLiked(postID, settled)
        }
    }

    private func setLiked(_ postID: Int64, _ liked: Bool) {
        if let i = feed.posts.firstIndex(where: { $0.id == postID }) {
            feed.posts[i].setLiked(liked)
        }
        visits[postID]?.setLiked(liked)
    }

    @discardableResult
    private func mutate(
        _ parts: Part..., with person: Person? = nil, failing message: String? = nil,
        _ send: @escaping @MainActor (SpaceLogin) async throws -> Void,
        undo: @escaping @MainActor () -> Void = {}
    ) -> Task<Bool, Never>? {
        mutateParts(parts, with: person, failing: message, send, undo: undo)
    }

    @discardableResult
    private func mutateParts(
        _ parts: [Part], orderedBy order: [Part]? = nil, with person: Person? = nil,
        failing message: String? = nil,
        _ send: @escaping @MainActor (SpaceLogin) async throws -> Void,
        undo: @escaping @MainActor () -> Void = {}
    ) -> Task<Bool, Never>? {
        guard let login else { return nil }
        let order = order ?? parts
        let earlier = order.compactMap { changes[$0] }
        for part in parts {
            reads[part] = nil
            writes[part, default: 0] += 1
        }
        let sending = Task {
            for change in earlier { _ = await change.value }
            guard self.login === login else { return false }
            var failure: Error?
            do { try await call(send) } catch { failure = error }
            guard self.login === login else { return failure == nil }
            for part in parts {
                reads[part] = nil
                writes[part, default: 0] -= 1
            }
            if parts.contains(.chatSummaries) { settledDuringRead.formUnion(parts) }
            if let failure {
                undo()
                if let message { notice = Self.notReady(failure, person) ?? message }
            }
            for part in parts where writes[part, default: 0] == 0 {
                if case .readReceipt = part { continue }
                if case .messages(let id) = part, threadState[id] == .current {
                    threadState[id] = .awaitingSendSummary
                    continue
                }
                if part == .chatSummaries, writes[.people, default: 0] > 0 { continue }
                scheduleReload(part)
            }
            return failure == nil
        }
        for part in order { changes[part] = sending }
        return sending
    }

    func publish(_ photos: [NewPhoto], _ caption: String, request: String) async throws -> Int64 {
        var answer = Result<Post, Error>.failure(SpaceError.SignedOut)
        let caption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        let task = mutate(.feed, .own) { [self] login in
            do {
                let post = try await login.publish(
                    photos: photos, caption: caption, request: request)
                answer = .success(post)
                guard self.login === login else { return }
                notePictures(of: post)
                feed.posts.removeAll { $0.id == post.id }
                feed.posts.insert(post, at: 0)
                own.posts.removeAll { $0.id == post.id }
                own.posts.insert(post, at: 0)
            } catch {
                answer = .failure(error)
                throw error
            }
        }
        _ = await task?.value
        return try answer.get().id
    }

    @discardableResult
    func removePost(_ postID: Int64) -> Task<Bool, Never>? {
        guard let post = post(postID), post.author.id == me.id else { return nil }
        let isListed = feed.posts.contains(where: { $0.id == postID })
        let isOwn = own.posts.contains(where: { $0.id == postID })
        feed.posts.removeAll { $0.id == postID }
        own.posts.removeAll { $0.id == postID }
        let visited = visits.removeValue(forKey: postID)
        return mutate(.feed, .own, .comments(postID), failing: Strings.couldntDeletePost) {
            [self] login in
            try await login.deletePost(post: postID)
            guard self.login === login else { return }
            var commentIDs = Set(discussions.removeValue(forKey: postID)?.map(\.id) ?? [])
            for (id, entry) in deletingComments where entry.postID == postID {
                commentIDs.insert(id)
            }
            for id in commentIDs {
                wantedCommentReactions[id] = nil
                removingCommentReactions = removingCommentReactions.filter {
                    $0.key.commentID != id
                }
                deletingComments[id] = nil
            }
            pictures.evictDecoded()
        } undo: { [self] in
            if isListed { feed.posts = (feed.posts + [post]).newestFirst }
            if isOwn { own.posts = (own.posts + [post]).newestFirst }
            if let visited { visits[postID] = visited }
        }
    }

    func comments(_ postID: Int64) -> [Comment] { discussions[postID] ?? [] }
    func isSendingComment(_ id: String) -> Bool { sendingComments.contains(id) }
    func commentCount(_ post: Post) -> Int {
        discussions[post.id]?.count ?? Int(post.comments)
    }

    func commentsFailed(_ postID: Int64) -> Bool {
        discussions[postID] == nil && failed.contains(.comments(postID))
    }

    func loadComments(_ postID: Int64) async { await load(.comments(postID)) }

    @discardableResult
    func addComment(_ postID: Int64, _ text: String) -> Task<Bool, Never>? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let post = post(postID), post.readable else { return nil }
        let wasLoaded = discussions[postID] != nil
        let commentID = UUID().uuidString
        let comment = Comment(
            id: commentID, author: me, text: text,
            createdAtMs: Int64(Date.now.timeIntervalSince1970 * 1000), canDelete: true,
            reactions: [])
        sendingComments.insert(commentID)
        discussions[postID, default: []].append(comment)
        return mutate(.comments(postID), failing: Strings.couldntPostComment) {
            [self] login in
            try await login.addComment(
                author: post.author.id, post: postID, id: commentID, text: text)
            guard self.login === login else { return }
            sendingComments.remove(commentID)
        } undo: { [self] in
            sendingComments.remove(commentID)
            discussions[postID]?.removeAll { $0.id == commentID }
            if !wasLoaded, comments(postID).isEmpty { discussions[postID] = nil }
            giveBack(text, to: .comment(postID: postID))
        }
    }

    @discardableResult
    func deleteComment(_ commentID: String, on postID: Int64) -> Task<Bool, Never>? {
        guard deletingComments[commentID] == nil,
            let i = discussions[postID]?.firstIndex(where: { $0.id == commentID }),
            let comment = discussions[postID]?.remove(at: i)
        else { return nil }
        let fallback = confirmedComment(comment)
        deletingComments[commentID] = DeletingComment(postID: postID, comment: fallback)
        wantedCommentReactions[commentID] = nil
        removingCommentReactions = removingCommentReactions.filter {
            $0.key.commentID != commentID
        }
        return mutate(.comments(postID), failing: Strings.couldntDeleteComment) {
            [self] login in
            try await login.deleteComment(post: postID, comment: commentID)
            guard self.login === login else { return }
            self.deletingComments[commentID] = nil
        } undo: { [self] in
            guard let restored = deletingComments.removeValue(forKey: commentID)?.comment else {
                return
            }
            discussions[postID, default: []].insert(
                restored, at: min(i, comments(postID).count))
        }
    }

    @discardableResult
    func reactToComment(_ commentID: String, on postID: Int64, emoji: String) -> Task<Bool, Never>?
    {
        guard !sendingComments.contains(commentID), deletingComments[commentID] == nil,
            let post = post(postID), post.readable,
            let comment = comments(postID).first(where: { $0.id == commentID })
        else { return nil }
        let previous = comment.reactions.first(where: \.mine)?.emoji
        let next: String? = previous == emoji ? nil : emoji
        setCommentReaction(commentID, on: postID, next)
        if var pending = wantedCommentReactions[commentID] {
            pending.emoji = next
            wantedCommentReactions[commentID] = pending
            return nil
        }
        wantedCommentReactions[commentID] = WantedReaction(emoji: next, settled: previous)
        guard login != nil else { return nil }
        var settled = previous
        return mutateParts([.comments(postID)], failing: Strings.couldntSaveReaction) {
            [self] login in
            while self.login === login, let target = self.wantedCommentReactions[commentID],
                target.emoji != settled
            {
                let emoji = target.emoji
                try await login.reactToComment(
                    author: post.author.id, post: postID, comment: commentID, emoji: emoji)
                guard self.login === login else { return }
                settled = emoji
                if var pending = self.wantedCommentReactions[commentID] {
                    pending.settled = emoji
                    self.wantedCommentReactions[commentID] = pending
                }
                if var deleted = self.deletingComments[commentID] {
                    deleted.comment.reactions = self.withOwnReaction(
                        deleted.comment.reactions, emoji)
                    self.deletingComments[commentID] = deleted
                }
            }
            guard self.login === login else { return }
            self.wantedCommentReactions[commentID] = nil
        } undo: { [self] in
            self.wantedCommentReactions[commentID] = nil
            self.setCommentReaction(commentID, on: postID, settled)
        }
    }

    @discardableResult
    func removeCommentReaction(by actorID: String, from commentID: String, on postID: Int64)
        -> Task<Bool, Never>?
    {
        guard !sendingComments.contains(commentID), deletingComments[commentID] == nil else {
            return nil
        }
        if actorID == me.id {
            guard
                let own = comments(postID).first(where: { $0.id == commentID })?.reactions.first(
                    where: \.mine)
            else { return nil }
            return reactToComment(commentID, on: postID, emoji: own.emoji)
        }
        let key = CommentReactionKey(commentID: commentID, actorID: actorID)
        guard let post = post(postID), post.author.id == me.id,
            removingCommentReactions[key] == nil,
            let (removed, position) = discussions[postID]?.removeReaction(
                by: actorID, from: commentID)
        else { return nil }
        removingCommentReactions[key] = removed
        return mutate(.comments(postID), failing: Strings.couldntRemoveReaction) { [self] login in
            guard self.login === login, self.removingCommentReactions[key] != nil,
                self.deletingComments[commentID] == nil
            else { return }
            try await login.removeCommentReaction(post: postID, comment: commentID, actor: actorID)
            guard self.login === login else { return }
            self.removingCommentReactions[key] = nil
            if var deleted = self.deletingComments[commentID] {
                deleted.comment.reactions.removeAll { $0.actor.id == actorID }
                self.deletingComments[commentID] = deleted
            }
        } undo: { [self] in
            self.removingCommentReactions[key] = nil
            discussions[postID]?.restore(removed, at: position, on: commentID)
        }
    }

    private func confirmedComment(_ comment: Comment) -> Comment {
        var copy = comment
        if let pending = wantedCommentReactions[copy.id] {
            copy.reactions = withOwnReaction(copy.reactions, pending.settled)
        }
        for (key, removed) in removingCommentReactions
        where key.commentID == copy.id
            && !copy.reactions.contains(where: { $0.actor.id == key.actorID })
        {
            copy.reactions.append(removed)
        }
        return copy
    }

    private func settledComment(_ comment: Comment) -> Comment {
        var copy = comment
        let filtered = copy.reactions.filter {
            removingCommentReactions[
                CommentReactionKey(commentID: copy.id, actorID: $0.actor.id)] == nil
        }
        if let wanted = wantedCommentReactions[copy.id] {
            copy.reactions = withOwnReaction(filtered, wanted.emoji)
        } else {
            copy.reactions = filtered
        }
        return copy
    }

    private func withOwnReaction(_ current: [CommentReaction], _ emoji: String?)
        -> [CommentReaction]
    {
        let others = current.filter { !$0.mine }
        guard let emoji else { return others }
        return others + [CommentReaction(actor: me, emoji: emoji, mine: true)]
    }

    private func setCommentReaction(_ commentID: String, on postID: Int64, _ emoji: String?) {
        guard let i = discussions[postID]?.firstIndex(where: { $0.id == commentID }),
            var comment = discussions[postID]?[i]
        else { return }
        comment.reactions = withOwnReaction(comment.reactions, emoji)
        discussions[postID]?[i] = comment
    }

    func messages(_ friendID: String) -> [Message] { conversations[friendID]?.messages ?? [] }

    func messagesFailed(_ friendID: String) -> Bool {
        conversations[friendID] == nil && failed.contains(.messages(friendID))
    }

    func isLoadingMessages(_ friendID: String) -> Bool {
        conversations[friendID] == nil && !messagesFailed(friendID)
    }

    @discardableResult
    func loadMessages(_ friendID: String) async -> Bool {
        do {
            let applied = try await fetchMessages(friendID)
            if applied { failed.remove(.messages(friendID)) }
            return applied
        } catch {
            failed.insert(.messages(friendID))
            return false
        }
    }
    func hasEarlier(_ friendID: String) -> Bool { conversations[friendID]?.earlier != nil }
    func earlierCursor(_ friendID: String) -> String? { conversations[friendID]?.earlier }

    func loadEarlier(_ friendID: String) async {
        let part = Part.messages(friendID)
        let earlierPart = Part.earlier(friendID)
        guard let login, let cursor = conversations[friendID]?.earlier, paging.insert(part).inserted
        else {
            return
        }
        defer { paging.remove(part) }
        failed.remove(earlierPart)
        do {
            let thread = try await call { try await $0.messages(friend: friendID, before: cursor) }
            guard self.login === login, conversations[friendID]?.earlier == cursor else { return }
            conversations[friendID]?.prepend(thread)
        } catch {
            if self.login === login { failed.insert(earlierPart) }
        }
    }

    func last(_ friendID: String) -> LastMessage? { friends.first { $0.id == friendID }?.last }

    func quotedPost(_ quote: Quote) -> Post? {
        guard let post = post(quote.post), post.isShowable else { return nil }
        return post
    }

    @discardableResult
    func send(_ friendID: String, _ text: String, _ quote: Quote?) -> Task<Bool, Never>? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let person = friend(friendID) else { return nil }
        if let quote, quotedPost(quote)?.author.id != friendID { return nil }
        let localID = UUID().uuidString
        let nowMs = Int64(Date.now.timeIntervalSince1970 * 1000)
        let message = Message(
            id: localID, mine: true, text: text, quote: quote, reaction: nil, createdAtMs: nowMs)
        let wasLoaded = conversations[friendID] != nil
        let canVerify =
            threadState[friendID] == .current && conversations[friendID]?.hasQuotes == false
        if quote != nil || !canVerify { threadState[friendID] = nil }
        conversations[friendID, default: Conversation()].messages.append(message)
        reconcileLast(friendID)
        return mutateParts(
            [.messages(friendID), .chatSummaries], orderedBy: [.messages(friendID)], with: person,
            failing: Strings.couldntSendMessage
        ) { [self] login in
            let sent: Message
            if let quote {
                sent = try await login.replyToPost(
                    author: friendID, post: quote.post, picture: quote.picture, text: text)
            } else {
                sent = try await login.sendMessage(friend: friendID, text: text)
            }
            if let i = conversations[friendID]?.messages.firstIndex(where: { $0.id == localID }) {
                conversations[friendID]?.messages[i] = sent
                reconcileLast(friendID)
            }
        } undo: { [self] in
            threadState[friendID] = nil
            conversations[friendID]?.messages.removeAll { $0.id == localID }
            if !wasLoaded, messages(friendID).isEmpty { conversations[friendID] = nil }
            reconcileLast(friendID)
            giveBack(
                text, to: quote.map { .reply(postID: $0.post) } ?? .message(friendID: friendID))
        }
    }

    @discardableResult
    func toggleHeart(_ messageID: String, from friendID: String) -> Task<Bool, Never>? {
        guard let message = messages(friendID).first(where: { $0.id == messageID }), !message.mine
        else { return nil }
        return reactToMessage(messageID, from: friendID, emoji: message.reaction ?? "❤️")
    }

    @discardableResult
    func reactToMessage(_ messageID: String, from friendID: String, emoji: String)
        -> Task<Bool, Never>?
    {
        guard let message = messages(friendID).first(where: { $0.id == messageID }), !message.mine
        else { return nil }
        let previous = message.reaction
        let next: String? = previous == emoji ? nil : emoji
        if let next, !isValidEmoji(emoji: next) { return nil }
        setReaction(messageID, from: friendID, next)
        if var pending = wantedReactions[messageID] {
            pending.emoji = next
            wantedReactions[messageID] = pending
            return nil
        }
        wantedReactions[messageID] = WantedReaction(emoji: next, settled: previous)
        guard login != nil else { return nil }
        threadState[friendID] = nil
        var settled = previous
        return mutateParts(
            [.messages(friendID), .chatSummaries], orderedBy: [.messages(friendID)],
            with: friend(friendID),
            failing: Strings.couldntSaveReaction
        ) { [self] login in
            while self.login === login, let target = self.wantedReactions[messageID],
                target.emoji != settled
            {
                let emoji = target.emoji
                try await login.react(friend: friendID, message: messageID, emoji: emoji)
                guard self.login === login else { return }
                settled = emoji
                if var pending = self.wantedReactions[messageID] {
                    pending.settled = emoji
                    self.wantedReactions[messageID] = pending
                }
            }
            guard self.login === login else { return }
            self.wantedReactions[messageID] = nil
        } undo: { [self] in
            self.wantedReactions[messageID] = nil
            self.setReaction(messageID, from: friendID, settled)
        }
    }

    private func setReaction(_ messageID: String, from friendID: String, _ reaction: String?) {
        if let i = conversations[friendID]?.messages.firstIndex(where: { $0.id == messageID }) {
            conversations[friendID]?.messages[i].reaction = reaction
        }
    }

    private func setLast(_ friendID: String, _ last: LastMessage?) {
        if let i = friends.firstIndex(where: { $0.id == friendID }) { friends[i].last = last }
    }

    private func latestMessage(_ friendID: String) -> LastMessage? {
        guard let latest = conversations[friendID]?.messages.last else { return nil }
        return LastMessage(
            text: latest.text, mine: latest.mine, reaction: latest.reaction,
            createdAtMs: latest.createdAtMs)
    }

    private func reconcileLast(_ friendID: String) {
        if let latest = latestMessage(friendID) { setLast(friendID, latest) }
    }

    @discardableResult
    func poke(_ friendID: String) -> Task<Bool, Never>? {
        guard let person = friend(friendID) else { return nil }
        return mutate(failing: Strings.couldntPoke(plainName(person))) {
            try await $0.poke(friend: friendID)
        }
    }

    @discardableResult
    func markRead(_ friendID: String) -> Task<Bool, Never>? {
        let thread = Part.messages(friendID)
        if writes[thread, default: 0] > 0 {
            threadState[friendID] = nil
        } else if threadState[friendID] == .awaitingSendSummary {
            threadState[friendID] = .requiresReload
        } else if threadState[friendID] == .current {
            threadState[friendID] = .awaitingReceiptSummary
        }
        let wasUnread: Bool
        if let i = friends.firstIndex(where: { $0.id == friendID }) {
            wasUnread = friends[i].unread
            friends[i].unread = false
        } else {
            wasUnread = false
        }
        return mutateParts(
            [.readReceipt(friendID), .chatSummaries], orderedBy: [thread]
        ) {
            try await $0.markRead(friend: friendID)
        } undo: { [self] in
            cancelReceiptCheck(friendID)
            guard wasUnread, let i = friends.firstIndex(where: { $0.id == friendID }) else {
                return
            }
            friends[i].unread = true
        }
    }

    func takeUnsent(_ draft: Draft) -> String? { unsent.removeValue(forKey: draft) }

    func keep(_ text: String, as draft: Draft) {
        guard login != nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        unsent[draft] = text
    }

    private func giveBack(_ text: String, to draft: Draft) {
        unsent[draft] = unsent[draft].map { text + "\n" + $0 } ?? text
    }

    @discardableResult
    func accept(_ requestID: Int64) -> Task<Bool, Never>? {
        guard let i = requests.firstIndex(where: { $0.id == requestID }) else { return nil }
        let request = requests.remove(at: i)
        friends.insert(Friend(person: request.person, unread: false, last: nil, chat: nil), at: 0)
        return mutateParts(
            [.people, .feed], orderedBy: [.people, .feed, .messages(request.person.id)],
            with: request.person,
            failing: Strings.couldntAcceptRequest
        ) {
            try await $0.acceptRequest(request: requestID)
        } undo: { [self] in
            friends.removeAll { $0.id == request.person.id }
            requests.insert(request, at: min(i, requests.count))
        }
    }

    @discardableResult
    func decline(_ requestID: Int64) -> Task<Bool, Never>? {
        removeRequest(
            requestID, from: \.requests, failing: Strings.couldntDeclineRequest
        )
    }

    @discardableResult
    func cancel(_ requestID: Int64) -> Task<Bool, Never>? {
        removeRequest(
            requestID, from: \.sent, failing: Strings.couldntCancelRequest)
    }

    private func removeRequest(
        _ requestID: Int64, from keyPath: ReferenceWritableKeyPath<SpaceModel, [FriendRequest]>,
        failing message: String
    ) -> Task<Bool, Never>? {
        guard let i = self[keyPath: keyPath].firstIndex(where: { $0.id == requestID }) else {
            return nil
        }
        let request = self[keyPath: keyPath].remove(at: i)
        return mutate(.people, failing: message) {
            try await $0.removeRequest(request: requestID)
        } undo: { [self] in
            self[keyPath: keyPath].insert(request, at: min(i, self[keyPath: keyPath].count))
        }
    }

    func addFriend(_ username: String) async throws -> FriendState {
        let state = try await call { try await $0.addFriend(username: username) }
        Task { try? await refresh() }
        return state
    }

    @discardableResult
    func unfriend(_ friendID: String) -> Task<Bool, Never>? {
        guard let i = friends.firstIndex(where: { $0.id == friendID }) else { return nil }
        let message = Strings.couldntRemoveFriend(plainName(friends[i].person))
        let entry = friends.remove(at: i)
        let removed = feed.posts.filter { $0.author.id == friendID }
        let removedVisits = visits.filter { $0.value.author.id == friendID }
        let conversation = conversations.removeValue(forKey: friendID)
        threadState[friendID] = nil
        feed.posts.removeAll { $0.author.id == friendID }
        visits = visits.filter { $0.value.author.id != friendID }
        pictures.evictDecoded()
        syncWidget(checksKept: true)
        return mutateParts(
            [.people, .feed], orderedBy: [.people, .feed, .messages(friendID)], failing: message
        ) { [self] login in
            try await login.unfriend(friend: friendID)
            pictures.evictDecoded()
        } undo: { [self] in
            friends.insert(entry, at: min(i, friends.count))
            conversations[friendID] = conversation
            feed.posts = (feed.posts + removed).newestFirst
            for (id, post) in removedVisits where visits[id] == nil { visits[id] = post }
            syncWidget(checksKept: true)
        }
    }

    func previewPost(_ ids: Set<String>) -> Post? {
        widgetSync.previewPost(ids, in: newest, friends: friends)
    }

    func widgetCopy(_ post: Post) -> WidgetPost {
        widgetSync.widgetCopy(post, friends: friends, me: me)
    }

    func restoreWidget() async { await widgetSync.restore() }
    func finishWidget() async { await widgetSync.finish() }
    func forgetWidget() async { await widgetSync.forget() }

    func saveWidget(_ ids: Set<String>) {
        widgetSync.save(ids, friends: friends)
        syncWidget(checksKept: true)
    }

    private func syncWidget(checksKept: Bool) {
        guard phase == .ready else { return }
        widgetSync.update(
            newest: newest, friends: friends, me: me, hasReadFeed: hasReadFeed,
            checksKept: checksKept,
            fetchPost: { [weak self] postID, authorID in
                guard let self else { throw CancellationError() }
                return try await self.call { try await $0.post(author: authorID, post: postID) }
            },
            jpeg: { [weak self] id, edge in
                try await self?.pictures.jpeg(id, edge: edge)
            },
            onKept: { [weak self] postID, post in
                guard let self else { return }
                if let post {
                    self.notePictures(of: post)
                    self.visits[post.id] = post
                } else {
                    self.visits[postID] = nil
                }
            })
    }

    func open(_ url: URL) {
        link = url
        followLink()
    }

    private func followLink() {
        guard phase == .ready, let url = link else { return }
        link = nil
        linkFetch?.cancel()
        if url == FriendWidget.settingsLink { return deepLinkSettings = true }
        guard let (postID, authorID, page) = widgetSync.parseLink(url, friends: friends) else {
            return
        }
        let tapped = PostLink(postID: postID, page: page)
        if post(postID) != nil { return deepLinkPost = tapped }
        linkFetch = Task {
            do { try await fetchPost(postID, by: authorID) } catch {
                if !Task.isCancelled { notice = SpaceRuntime.message(error) }
                return
            }
            guard !Task.isCancelled, widgetSync.ids.contains(authorID),
                friend(authorID) != nil, post(postID)?.author.id == authorID
            else { return }
            deepLinkPost = tapped
        }
    }
}
