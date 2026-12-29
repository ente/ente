import EnteComponents
import SwiftUI

struct HomeScreen: View {
    let model: SpaceModel
    @Environment(SpaceUI.self) private var ui
    @State private var selectedPersonID: String?

    private var shown: [Post] {
        guard let selectedPersonID else { return model.posts }
        if selectedPersonID == model.me.id { return model.ownPosts }
        return model.posts.filter { $0.author.id == selectedPersonID }
    }

    private var fresh: [Post] { shown.filter { $0.fresh && $0.isShowable } }
    private var earlier: [Post] { shown.filter { !($0.fresh && $0.isShowable) } }

    private var people: [Person] {
        var seen = Set<String>()
        let authors = model.posts.map(\.author).filter {
            $0.id != model.me.id && seen.insert($0.id).inserted
        }
        return authors + [model.me]
    }

    private var whisper: LocalizedStringKey {
        if selectedPersonID == model.me.id { return "Your posts" }
        if let id = selectedPersonID,
            let person = model.posts.first(where: { $0.author.id == id })?.author
        {
            return "Posts by \(model.plainName(person))"
        }
        let count = model.posts.count { $0.fresh && $0.isShowable && !model.isMine($0) }
        return count == 0
            ? "Nothing new since you last looked"
            : "\(count) new since you last looked"
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Gap.lg) {
                header
                if !model.posts.isEmpty { peopleRail }

                ForEach(fresh) { post in
                    FreshCard(post: post, model: model)
                        .task { if isNearEnd(post) { await model.loadMore() } }
                }

                if !fresh.isEmpty {
                    HStack(spacing: Gap.md) {
                        Rectangle().fill(Ink.line).frame(height: 1)
                        Text("You're all caught up")
                            .font(.spaceLabel)
                            .foregroundStyle(Ink.dust)
                            .fixedSize()
                        Rectangle().fill(Ink.line).frame(height: 1)
                    }
                    .padding(.vertical, Gap.sm)
                    .accessibilityElement(children: .combine)
                }

                if !earlier.isEmpty {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: Gap.md),
                            GridItem(.flexible(), spacing: Gap.md),
                        ],
                        spacing: Gap.md
                    ) {
                        ForEach(earlier) { post in
                            WallTile(post: post, model: model)
                                .task { if isNearEnd(post) { await model.loadMore() } }
                        }
                    }
                }

                footer
            }
            .padding(.horizontal, SpaceMetrics.margin)
            .padding(.top, Gap.xs)
            .padding(.bottom, SpaceMetrics.barClearance)
        }
        .scrollIndicators(.hidden)
        .refreshable { await model.pullToRefresh() }
        .task(id: selectedPersonID == model.me.id) {
            if selectedPersonID == model.me.id { await model.loadOwnPosts() }
        }
        .onChange(of: ui.droppedPostID) { _, id in
            guard let id else { return }
            ui.droppedPostID = nil
            if selectedPersonID != nil && selectedPersonID != model.me.id {
                selectedPersonID = nil
            }
            Haptics.success()
            ui.say(
                model.friends.isEmpty
                    ? String(localized: "Posted.")
                    : String(localized: "Posted to your \(model.friends.count) friends"),
                symbol: "checkmark.circle.fill", tint: Ink.leaf)
            _ = id
        }
    }

    private var header: some View {
        HStack(spacing: Gap.md) {
            VStack(alignment: .leading, spacing: Gap.hair) {
                Text(verbatim: "Space")
                    .font(.spaceHero)
                    .foregroundStyle(Ink.paper)
                    .accessibilityAddTraits(.isHeader)
                Text(whisper)
                    .font(.spaceWhisper)
                    .foregroundStyle(Ink.dust)
            }
            Spacer(minLength: 0)
            Button {
                Haptics.tap()
                ui.showsYou = true
            } label: {
                Face(person: model.me, size: 42)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("You")
        }
    }

    private var peopleRail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: Gap.md) {
                ForEach(people) { person in
                    let selected = selectedPersonID == person.id
                    let hasNew =
                        person.id != model.me.id
                        && model.posts.contains {
                            $0.fresh && $0.isShowable && $0.author.id == person.id
                        }
                    Button {
                        Haptics.tick()
                        withAnimation(.settle) {
                            selectedPersonID = selected ? nil : person.id
                        }
                    } label: {
                        VStack(spacing: Gap.xs) {
                            Face(person: person, size: 52, ring: hasNew ? Ink.paper : .clear)
                            Text(
                                person.id == model.me.id
                                    ? String(localized: "You") : person.displayName
                            )
                            .font(.spaceSmall)
                            .foregroundStyle(selected ? Ink.paper : Ink.dust)
                            .lineLimit(1)
                        }
                        .frame(width: 68)
                        .opacity(selectedPersonID != nil && !selected ? 0.42 : 1)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, -SpaceMetrics.margin)
        .contentMargins(.horizontal, SpaceMetrics.margin, for: .scrollContent)
    }

    @ViewBuilder private var footer: some View {
        if shown.isEmpty {
            VStack(spacing: Gap.md) {
                if selectedPersonID != nil {
                    Text("No photos here yet.")
                        .font(.spaceTitle)
                        .foregroundStyle(Ink.paper)
                    ActionButton(
                        String(localized: "Show everyone"), size: .small, density: .compact
                    ) { selectedPersonID = nil }
                } else {
                    Text("No photos yet.")
                        .font(.spaceTitle)
                        .foregroundStyle(Ink.paper)
                    Text("Post one, or add a friend to see theirs.")
                        .font(.spaceProse)
                        .foregroundStyle(Ink.dust)
                        .multilineTextAlignment(.center)
                    ActionButton(String(localized: "Post a photo")) {
                        Haptics.tap()
                        ui.composing = true
                    }
                    ActionButton(String(localized: "Add a friend"), variant: .secondary) {
                        Haptics.tap()
                        ui.adding = true
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Gap.xxl)
        } else if model.feedFailed {
            LoadFailure(text: "Couldn't load earlier posts.") { await model.loadEarlierPosts() }
                .frame(maxWidth: .infinity)
        } else if selectedPersonID == model.me.id {
            if model.hasMoreOwnPosts {
                ActionButton(
                    String(localized: "Load earlier"), variant: .link, size: .small,
                    density: .compact
                ) { Task { await model.loadMoreOwnPosts() } }
                .frame(maxWidth: .infinity)
            } else {
                Text("That's everything.")
                    .font(.spaceWhisper)
                    .foregroundStyle(Ink.faint)
                    .frame(maxWidth: .infinity)
                    .padding(.top, Gap.sm)
            }
        } else if selectedPersonID != nil && model.hasMore {
            ActionButton(
                String(localized: "Load earlier"), variant: .link, size: .small, density: .compact
            ) { Task { await model.loadMore() } }
            .frame(maxWidth: .infinity)
        } else if model.hasMore || !model.hasReadFeed {
            ProgressView().tint(Ink.dust).frame(maxWidth: .infinity).padding(.vertical, Gap.md)
        } else {
            Text("That's everything.")
                .font(.spaceWhisper)
                .foregroundStyle(Ink.faint)
                .frame(maxWidth: .infinity)
                .padding(.top, Gap.sm)
        }
    }

    private func isNearEnd(_ post: Post) -> Bool {
        selectedPersonID != model.me.id && shown.suffix(6).contains { $0.id == post.id }
    }
}

private struct FreshCard: View {
    let post: Post
    let model: SpaceModel
    @Environment(SpaceUI.self) private var ui
    @State private var page = 0
    @State private var heartPop = 0

    var body: some View {
        let aspect = model.pictures.printAspect(post.photos[0].picture)
        VStack(alignment: .leading, spacing: Gap.sm) {
            ZStack {
                TabView(selection: $page) {
                    ForEach(Array(post.photos.enumerated()), id: \.offset) { index, photo in
                        Picture(id: photo.picture)
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .aspectRatio(aspect, contentMode: .fit)
                .overlay(alignment: .bottom) {
                    LinearGradient(
                        colors: [.clear, Ink.shade], startPoint: .center, endPoint: .bottom
                    )
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: Gap.xs) {
                        if post.photo(at: page).video { VideoBadge() }
                        if post.photos.count > 1 {
                            CarouselDots(count: post.photos.count, index: page)
                        }
                    }
                    .padding(Gap.md)
                }
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: Gap.sm) {
                        Face(person: post.author, size: 32)
                        PersonName(person: post.author, model: model)
                        Spacer(minLength: 0)
                        Text(post.age).font(.spaceLabel).foregroundStyle(Ink.onPhoto)
                    }
                    .padding(Gap.md)
                }
                .clipShape(RoundedRectangle(cornerRadius: Corner.xl, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { love() }
                .onTapGesture { ui.openPost(post.id, in: model, imageIndex: page) }

                HeartPop(trigger: heartPop)
            }

            HStack(alignment: .top, spacing: Gap.md) {
                VStack(alignment: .leading, spacing: Gap.xs) {
                    if let caption = post.caption, !caption.isEmpty {
                        Text(caption)
                            .font(.spaceProseLarge)
                            .foregroundStyle(Ink.paper)
                    }
                    let count = model.commentCount(post)
                    if count > 0 {
                        Button {
                            ui.openPost(post.id, in: model, imageIndex: page)
                        } label: {
                            Label("\(count) comments", systemImage: "bubble.left.fill")
                                .font(.spaceSmall)
                                .foregroundStyle(Ink.dust)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
                LikeMark(post: post, model: model)
            }
            .padding(.horizontal, Gap.xs)
        }
        .accessibilityElement(children: .contain)
    }

    private func love() {
        guard !model.isMine(post) else { return }
        if !post.liked { model.toggleLike(post.id) }
        Haptics.heart()
        heartPop += 1
    }
}

private struct WallTile: View {
    let post: Post
    let model: SpaceModel
    @Environment(SpaceUI.self) private var ui
    @State private var heartPop = 0

    var body: some View {
        if !post.isShowable {
            VStack(spacing: Gap.sm) {
                Image(systemName: "eye.slash").font(.title3).foregroundStyle(Ink.faint)
                Text("This post is unavailable").font(.spaceLabel).foregroundStyle(Ink.dust)
                Text("\(model.plainName(post.author)) removed it or changed who can see it.")
                    .font(.spaceWhisper)
                    .foregroundStyle(Ink.faint)
                    .multilineTextAlignment(.center)
            }
            .padding(Gap.lg)
            .frame(maxWidth: .infinity, minHeight: 140)
            .background {
                RoundedRectangle(cornerRadius: Corner.lg, style: .continuous)
                    .strokeBorder(Ink.faint, style: StrokeStyle(lineWidth: 1.2, dash: [6, 6]))
            }
            .accessibilityElement(children: .combine)
        } else {
            let first = post.photos[0]
            ZStack {
                Picture(id: first.picture)
                    .aspectRatio(4 / 5, contentMode: .fill)
                    .frame(minHeight: 160)
                    .overlay(alignment: .bottom) {
                        LinearGradient(
                            colors: [.clear, Ink.scrim], startPoint: .center, endPoint: .bottom
                        )
                        .allowsHitTesting(false)
                    }
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: Gap.xs) {
                            Face(person: post.author, size: 22)
                            Text(
                                model.isMine(post)
                                    ? String(localized: "You") : model.plainName(post.author)
                            )
                            .font(.spaceSmall)
                            .foregroundStyle(Ink.onPhoto)
                            .lineLimit(1)
                            Spacer(minLength: 0)
                            if post.liked {
                                Image(systemName: "heart.fill")
                                    .font(.caption.bold())
                                    .foregroundStyle(Ink.ember)
                            }
                        }
                        .padding(Gap.sm)
                    }
                    .overlay(alignment: .topTrailing) {
                        if first.video {
                            VideoBadge().padding(Gap.sm)
                        } else if post.photos.count > 1 {
                            Image(systemName: "square.on.square.fill")
                                .font(.caption.bold())
                                .foregroundStyle(Ink.onPhoto)
                                .shadow(radius: 3)
                                .padding(Gap.sm)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Corner.lg, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { love() }
                    .onTapGesture { ui.openPost(post.id, in: model) }
                    .contextMenu {
                        if !model.isMine(post) {
                            Button(
                                post.liked ? "Unlike" : "Like",
                                systemImage: post.liked ? "heart.slash" : "heart"
                            ) {
                                model.toggleLike(post.id)
                            }
                        }
                    }

                HeartPop(trigger: heartPop)
            }
        }
    }

    private func love() {
        guard !model.isMine(post) else { return }
        if !post.liked { model.toggleLike(post.id) }
        Haptics.heart()
        heartPop += 1
    }
}
