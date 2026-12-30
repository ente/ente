import EnteWidgets
import Foundation
import WidgetKit

struct WidgetSettings: Codable, Equatable {
    struct Published: Codable, Equatable {
        let postID: Int64?
        let authorID: String?
        let avatar: String?
        var pictures: [String]
        var content: WidgetContent
    }

    struct Record: Codable, Equatable {
        var published: Published
        let at: Date

        var expires: Date { at + 24 * 60 * 60 }
    }

    var ids: Set<String>
    var record: Record?

    init(ids: Set<String>, record: Record? = nil) {
        self.ids = ids
        self.record = record
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        ids = try values.decode(Set<String>.self, forKey: .ids)
        record = try? values.decode(Record.self, forKey: .record)
    }

    func post(in posts: [Post], friends: [Friend]) -> Post? {
        let selected = ids.intersection(friends.map(\.id))
        return posts.first { selected.contains($0.author.id) && $0.isShowable }
    }
}

@MainActor
final class SpaceWidgetSync {
    private let settingsURL: URL
    private let snapshots: WidgetSnapshots<WidgetContent>
    private var settings = WidgetSettings(ids: [])
    private var wanted: WidgetSettings.Record?
    private var kept: Post?
    private var task: Task<Void, Never>?

    var ids: Set<String> { settings.ids }

    init() {
        guard
            let appGroup = Bundle.main.infoDictionary?["AccountAppGroup"] as? String,
            let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: appGroup)
        else { preconditionFailure("Missing the Space App Group") }
        settingsURL = container.appending(path: "friends.json")
        snapshots = FriendWidget.snapshots
    }

    func restore() async {
        let saved = await Task.detached { [settingsURL, snapshots] in
            guard let data = try? Data(contentsOf: settingsURL),
                var saved = try? JSONDecoder().decode(WidgetSettings.self, from: data)
            else { return WidgetSettings(ids: []) }
            if let record = saved.record,
                !snapshots.contains(record.published.content, expires: record.expires)
            {
                saved.record = nil
            }
            return saved
        }.value
        settings = saved
        wanted = saved.record
    }

    func previewPost(_ ids: Set<String>, in posts: [Post], friends: [Friend]) -> Post? {
        let preview = WidgetSettings(ids: ids)
        let keptPost = [kept].compactMap(\.self).filter {
            $0.id == settings.record?.published.postID
        }
        return preview.post(in: posts + keptPost, friends: friends)
    }

    func prune(to friends: [Friend]) {
        let valid = settings.ids.intersection(friends.map(\.id))
        guard valid != settings.ids else { return }
        settings.ids = valid
        saveSettings()
    }

    func save(_ ids: Set<String>, friends: [Friend]) {
        settings.ids = ids.intersection(friends.map(\.id))
        saveSettings()
    }

    func forget() {
        settings = WidgetSettings(ids: [])
        saveSettings()
    }

    func finish() async { await task?.value }

    func revoke() {
        task?.cancel()
        wanted = nil
        kept = nil
        guard settings.record != nil || snapshots.isPublished else { return }
        settings.record = nil
        saveSettings()
        try? snapshots.revoke()
        WidgetCenter.shared.reloadTimelines(ofKind: FriendWidget.kind)
    }

    func parseLink(_ url: URL, friends: [Friend]) -> (Int64, String, Int)? {
        guard let record = settings.record, Date.now < record.expires else { return nil }
        let shown = record.published
        guard let post = shown.content.post, let postID = shown.postID,
            let authorID = shown.authorID,
            isChosen(shown, friends: friends),
            let page = post.videos.indices.first(where: { url == post.link(to: $0) })
        else { return nil }
        return (postID, authorID, page)
    }

    func widgetCopy(_ post: Post, friends: [Friend], me: Person) -> WidgetPost {
        let shown = wanted?.published
        let pictures = Array(post.photos.prefix(WidgetPost.limit).map(\.picture))
        let known =
            shown?.postID == post.id && shown?.pictures == pictures
            ? shown?.content.post?.tap : nil
        let isNamesake = ([me] + friends.map(\.person)).contains {
            $0.id != post.author.id && $0.displayName == post.author.displayName
        }
        return WidgetPost(
            tap: known ?? UUID(), name: post.author.displayName, username: post.author.username,
            initial: post.author.initial, isNamesake: isNamesake, createdAt: post.createdAt,
            videos: post.photos.prefix(WidgetPost.limit).map(\.video))
    }

    func update(
        newest: [Post], friends: [Friend], me: Person, hasReadFeed: Bool, checksKept: Bool,
        fetchPost: @escaping @MainActor (Int64, String) async throws -> Post,
        jpeg: @escaping @MainActor (String, CGFloat) async throws -> Data?,
        onKept: @escaping @MainActor (Int64, Post?) -> Void
    ) {
        guard !settings.ids.isEmpty else { return revoke() }
        if let shown = settings.record?.published, shown.authorID != nil,
            !isChosen(shown, friends: friends)
        {
            revoke()
        }
        if !hasReadFeed, let shown = settings.record?.published, isChosen(shown, friends: friends) {
            return
        }
        if let post = settings.post(in: newest, friends: friends) {
            return renew(with: post, friends: friends, me: me, jpeg: jpeg)
        }
        guard let shown = settings.record?.published, isChosen(shown, friends: friends),
            let postID = shown.postID, let authorID = shown.authorID
        else {
            return renew(with: nil, friends: friends, me: me, jpeg: jpeg)
        }
        guard checksKept else { return }
        task?.cancel()
        task = Task {
            var post: Post?
            do {
                post = try await fetchPost(postID, authorID)
            } catch SpaceError.NotFound {
            } catch { return }
            guard !Task.isCancelled else { return }
            if post?.isShowable != true { post = nil }
            onKept(postID, post)
            kept = post
            let next = record(of: post, friends: friends, me: me)
            if isDue(next, after: wanted) {
                await publish(next, with: post, friends: friends, jpeg: jpeg)
            }
        }
    }

    private func renew(
        with post: Post?, friends: [Friend], me: Person,
        jpeg: @escaping @MainActor (String, CGFloat) async throws -> Data?
    ) {
        let next = record(of: post, friends: friends, me: me)
        guard isDue(next, after: wanted) else { return }
        task?.cancel()
        wanted = next
        task = Task { await publish(next, with: post, friends: friends, jpeg: jpeg) }
    }

    private func publish(
        _ next: WidgetSettings.Record, with post: Post?, friends: [Friend],
        jpeg: @escaping @MainActor (String, CGFloat) async throws -> Data?
    ) async {
        var next = next
        var files: [String: Data] = [:]
        var photoCount = 0
        var isShort = false
        if let post {
            let row = post.photos.prefix(WidgetPost.limit)
            for photo in row {
                guard let data = try? await jpeg(photo.picture, 1100) else { break }
                files[WidgetPost.photo(photoCount)] = data
                photoCount += 1
            }
            isShort = photoCount < row.count
            if photoCount > 0, !post.author.avatar.isEmpty {
                files[WidgetPost.face] = try? await jpeg(post.author.avatar, 96)
            }
        }
        guard !Task.isCancelled else { return }
        if let authorID = post?.author.id, !settings.ids.contains(authorID) { return }
        if post != nil, photoCount == 0 {
            if let shown = settings.record, isChosen(shown.published, friends: friends) {
                return wanted = shown
            }
            next = WidgetSettings.Record(
                published: WidgetSettings.Published(
                    postID: nil, authorID: nil, avatar: nil, pictures: [],
                    content: WidgetContent(post: nil)),
                at: .now)
        } else if isShort, let shown = settings.record,
            shown.published.postID == next.published.postID,
            shown.published.pictures == next.published.pictures,
            isChosen(shown.published, friends: friends)
        {
            return wanted = shown
        } else if isShort {
            next.published.pictures.removeSubrange(photoCount...)
            next.published.content.post?.videos.removeSubrange(photoCount...)
        }
        guard
            (try? snapshots.publish(next.published.content, files: files, expires: next.expires))
                != nil
        else {
            return wanted = settings.record
        }
        wanted = next
        settings.record = next
        saveSettings()
        WidgetCenter.shared.reloadTimelines(ofKind: FriendWidget.kind)
    }

    private func isDue(_ next: WidgetSettings.Record, after last: WidgetSettings.Record?) -> Bool {
        guard let last else { return true }
        return next.published != last.published
            || next.at.timeIntervalSince(last.at) > 6 * 60 * 60
    }

    private func isChosen(_ shown: WidgetSettings.Published, friends: [Friend]) -> Bool {
        shown.authorID.map { id in
            settings.ids.contains(id) && friends.contains { $0.id == id }
        } ?? false
    }

    private func record(of post: Post?, friends: [Friend], me: Person) -> WidgetSettings.Record {
        let pictures = post?.photos.prefix(WidgetPost.limit).map(\.picture) ?? []
        return WidgetSettings.Record(
            published: WidgetSettings.Published(
                postID: post?.id, authorID: post?.author.id, avatar: post?.author.avatar,
                pictures: pictures,
                content: WidgetContent(post: post.map { widgetCopy($0, friends: friends, me: me) })),
            at: .now)
    }

    private func saveSettings() {
        try? JSONEncoder().encode(settings).write(to: settingsURL, options: .atomic)
    }
}
