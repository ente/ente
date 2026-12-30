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

    func save(to url: URL) {
        try? JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

@MainActor
final class SpaceWidgetSync {
    private struct DeferredRefresh {
        let checksKept: Bool
        let run: () -> Void
    }

    private let settingsURL: URL
    private let snapshots: WidgetSnapshots<WidgetContent>
    private var settings = WidgetSettings(ids: [])
    private var wanted: WidgetSettings.Record?
    private var kept: Post?
    private var task: Task<Void, Never>?
    private var writing: Task<Void, Never>?
    private var publishing:
        (record: WidgetSettings.Record, worker: Task<Bool, Never>, refresh: DeferredRefresh?)?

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
        let pending = writing
        let saved = await Task.detached { [settingsURL, snapshots] in
            await pending?.value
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
        guard writing == pending else { return }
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
        save(settings.ids, friends: friends)
    }

    func save(_ ids: Set<String>, friends: [Friend]) {
        let valid = ids.intersection(friends.map(\.id))
        guard valid != settings.ids else { return }
        settings.ids = valid
        if valid.isEmpty || invalidateRemovedFriends(friends) {
            revoke(savingSelection: true)
        } else {
            enqueue { [self] in await saveSettings() }
        }
    }

    func forget() async {
        settings.ids = []
        revoke(savingSelection: true)
        await writing?.value
    }

    func finish() async {
        while true {
            let preparing = task
            await preparing?.value
            let pending = writing
            await pending?.value
            if task == preparing && writing == pending { return }
        }
    }

    private func enqueue(_ write: @escaping @MainActor () async -> Void) {
        writing = Task { [writing] in
            await writing?.value
            await write()
        }
    }

    func revoke(savingSelection: Bool = false) {
        task?.cancel()
        task = nil
        publishing?.worker.cancel()
        publishing?.refresh = nil
        wanted = nil
        kept = nil
        let hadRecord = settings.record != nil
        settings.record = nil
        enqueue { [self] in
            let changed = await Task.detached { [settings, settingsURL, snapshots] in
                let changed = hadRecord || snapshots.isPublished
                if changed { try? snapshots.revoke() }
                if changed || savingSelection { settings.save(to: settingsURL) }
                return changed
            }.value
            if changed { WidgetCenter.shared.reloadTimelines(ofKind: FriendWidget.kind) }
        }
    }

    private func invalidateRemovedFriends(_ friends: [Friend]) -> Bool {
        func invalid(_ record: WidgetSettings.Record?) -> Bool {
            guard let shown = record?.published, shown.authorID != nil else { return false }
            return !isChosen(shown, friends: friends)
        }
        if invalid(settings.record) { return true }
        if invalid(publishing?.record) { publishing?.worker.cancel() }
        if invalid(wanted) {
            task?.cancel()
            task = nil
            wanted = settings.record
        }
        return false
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
        if invalidateRemovedFriends(friends) { revoke() }
        if let publishing {
            let verify = checksKept || publishing.refresh?.checksKept == true
            self.publishing?.refresh = DeferredRefresh(checksKept: verify) { [weak self] in
                self?.update(
                    newest: newest, friends: friends, me: me, hasReadFeed: hasReadFeed,
                    checksKept: verify, fetchPost: fetchPost, jpeg: jpeg, onKept: onKept)
            }
            return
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
        wanted = settings.record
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
                wanted = next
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
                guard !Task.isCancelled else { return }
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
        enqueue { [self, request = task, next, files] in
            guard request == task else { return }
            let worker = Task.detached { [snapshots] in
                guard !Task.isCancelled else { return false }
                return
                    (try? snapshots.publish(
                        next.published.content, files: files, expires: next.expires)) != nil
            }
            publishing = (next, worker, nil)
            defer {
                let refresh = publishing?.refresh
                publishing = nil
                wanted = settings.record
                refresh?.run()
            }
            guard await worker.value else { return }
            if worker.isCancelled {
                settings.record = nil
                await Task.detached { [snapshots] in try? snapshots.revoke() }.value
            } else {
                settings.record = next
            }
            await saveSettings()
            WidgetCenter.shared.reloadTimelines(ofKind: FriendWidget.kind)
        }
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

    private func saveSettings() async {
        await Task.detached { [settings, settingsURL] in settings.save(to: settingsURL) }.value
    }
}
