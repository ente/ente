import AppIntents
import EnteWidgets
import SwiftUI
import WidgetKit

private struct FriendEntry: TimelineEntry {
    enum Face {
        case photo(WidgetPost, page: Int, photo: UIImage, face: UIImage?)
        case neutral(LocalizedStringResource)
    }

    let face: Face
    var date = Date.now
}

private struct FriendProvider: TimelineProvider {
    func placeholder(in context: Context) -> FriendEntry {
        FriendEntry(face: .neutral("Choose friends"))
    }

    func getSnapshot(in context: Context, completion: @escaping (FriendEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entries(in: context)[0])
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FriendEntry>) -> Void) {
        completion(Timeline(entries: entries(in: context), policy: .never))
    }

    private func entries(in context: Context) -> [FriendEntry] {
        let old = LocalizedStringResource("Open Space to refresh")
        switch FriendWidget.snapshots.read(at: .now) {
        case .nothing: return [placeholder(in: context)]
        case .expired: return [FriendEntry(face: .neutral(old))]
        case .current(let snapshot):
            let entry = FriendEntry(face: face(of: snapshot))
            let ages =
                snapshot.content.post?.createdAt.postAgeChanges(
                    from: entry.date, to: snapshot.expires) ?? []
            return [entry] + ages.map { FriendEntry(face: entry.face, date: $0) }
                + [FriendEntry(face: .neutral(old), date: snapshot.expires)]
        }
    }

    private func face(of snapshot: WidgetSnapshots<WidgetContent>.Snapshot) -> FriendEntry.Face {
        guard let post = snapshot.content.post else { return .neutral("Nothing new yet") }
        let page = min(FriendWidget.snapshots.page(of: post.tap), post.videos.count - 1)
        guard let photo = snapshot.files[WidgetPost.photo(page)].flatMap(UIImage.init) else {
            return .neutral("Nothing new yet")
        }
        return .photo(
            post, page: page, photo: photo,
            face: snapshot.files[WidgetPost.face].flatMap(UIImage.init))
    }
}

struct NextPicture: AppIntent {
    static let title: LocalizedStringResource = "Next picture"
    static let isDiscoverable = false

    @Parameter(title: "Picture") var post: String
    @Parameter(title: "Picture") var page: Int

    init() {}

    init(post: UUID, page: Int) {
        self.post = post.uuidString
        self.page = page
    }

    func perform() async throws -> some IntentResult {
        if let id = UUID(uuidString: post) { try FriendWidget.snapshots.turn(to: page, of: id) }
        return .result()
    }
}

private struct FriendPicture: View {
    let post: WidgetPost
    let page: Int
    let photo: UIImage
    let face: UIImage?
    let now: Date

    private var count: Int { post.videos.count }

    var body: some View {
        FriendPhoto(post: post, page: page, now: now) {
            Image(uiImage: photo).resizable().scaledToFill()
        } avatar: {
            avatar
        }
        .privacySensitive()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .overlay(alignment: .trailing) {
            if count > 1 { flip }
        }
        .widgetURL(post.link(to: page))
    }

    private var spoken: LocalizedStringKey {
        let age = post.createdAt.spokenPostAge(at: now)
        return count > 1
            ? "\(post.name), \(post.username), photo, \(age), picture \(page + 1) of \(count)"
            : "\(post.name), \(post.username), photo, \(age)"
    }

    private var flip: some View {
        Button(intent: NextPicture(post: post.tap, page: (page + 1) % count)) {
            Color.clear.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Next picture")
        .frame(width: 56)
        .padding(.bottom, 54)
    }

    @ViewBuilder private var avatar: some View {
        if let face {
            Image(uiImage: face).resizable().scaledToFill()
        } else {
            Text(post.initial)
                .font(.caption2.weight(.heavy))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black.opacity(0.5))
        }
    }
}

private struct FriendFace: View {
    let entry: FriendEntry

    var body: some View {
        switch entry.face {
        case .photo(let post, let page, let photo, let face):
            FriendPicture(post: post, page: page, photo: photo, face: face, now: entry.date)
        case .neutral(let title):
            VStack(spacing: 12) {
                Image.space
                    .resizable()
                    .frame(width: 58, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 12)
            .widgetURL(FriendWidget.settingsLink)
        }
    }
}

@main
struct SpaceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: FriendWidget.kind, provider: FriendProvider()) { entry in
            FriendFace(entry: entry)
                .containerBackground(for: .widget) {
                    LinearGradient(
                        colors: [Color(red: 0.06, green: 0.2, blue: 0.12), .black],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                }
        }
        .configurationDisplayName("Friends")
        .description("See the latest photo from friends you choose in Space.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .containerBackgroundRemovable(false)
        .contentMarginsDisabled()
    }
}
