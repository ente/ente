import SwiftUI

struct HomeScreen: View {
    private static let drawSquiggle = Animation.easeOut(duration: 0.7).delay(0.25)
    private static let pullToRefresh: CGFloat = 110

    let model: SpaceModel
    @Environment(SpaceUI.self) private var ui
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var spread = false
    @State private var index = 0
    @State private var toss: CGFloat = 0
    @State private var slide: CGFloat = 0
    @State private var axis: Axis?
    @GestureState private var isDragging = false
    @State private var captionHeight: CGFloat = 0
    @State private var pages: [String: Int] = [:]
    @State private var hearts = Hearts()
    @State private var saidCaughtUp = false
    @State private var squiggle: CGFloat = 0
    @State private var falling: String?
    @State private var taught = false
    @State private var refreshing = false
    @Namespace private var table

    private var fresh: [SpacePost] { model.posts.filter(\.isNew) }
    private var older: [SpacePost] { model.posts.filter { !$0.isNew } }

    private var deck: [DeckItem] { marks.map(\.item) }

    private var marks: [RailMark] {
        let fresh = self.fresh
        let older = self.older
        var marks = fresh.map { RailMark(item: .post($0.id), post: $0) }
        if !fresh.isEmpty && !older.isEmpty { marks.append(RailMark(item: .caughtUp)) }
        marks += older.map { RailMark(item: .post($0.id), post: $0) }
        marks.append(RailMark(item: .end))
        return marks
    }

    var body: some View {
        let marks = self.marks
        let deck = marks.map(\.item)
        let top = min(index, deck.count - 1)
        VStack(spacing: 0) {
            header
            if spread && !model.posts.isEmpty {
                tableView
                    .transition(.opacity)
            } else {
                if !model.posts.isEmpty {
                    Rail(marks: marks, top: top, model: model, jump: jump)
                        .equatable()
                        .padding(.top, Gap.md)
                        .transition(.opacity)
                }
                GeometryReader { geo in
                    pile(deck, top: top, in: geo)
                }
                .padding(.top, Gap.md)
                .padding(.bottom, SpaceMetrics.barClearance - Gap.xl)
                .transition(.opacity)
            }
        }
        .onChange(of: deck) { old, new in index = DeckItem.place(of: index, from: old, to: new) }
        .onLostDrag(isDragging, $axis) {
            toss = 0
            slide = 0
        }
        .onChange(of: ui.droppedPostID) { _, id in drop(id) }
        .task(id: [index, model.hasMore ? 1 : 0]) {
            if model.hasMore, index > deck.count - 8 { await model.loadMore() }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: Gap.md) {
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
            if !model.posts.isEmpty {
                Button {
                    setSpread(!spread)
                } label: {
                    GlassIcon(symbol: spread ? "rectangle.stack.fill" : "square.grid.2x2.fill")
                }
                .buttonStyle(.press)
                .accessibilityLabel(spread ? "Stack the prints" : "Spread the prints out")
            }

            Button {
                Haptics.tap()
                ui.showsYou = true
            } label: {
                Face(person: model.me, size: 42)
            }
            .buttonStyle(.press)
            .accessibilityLabel("You")
        }
        .padding(.horizontal, SpaceMetrics.margin)
        .padding(.top, Gap.xs)
    }

    private var whisper: LocalizedStringKey {
        fresh.isEmpty
            ? "Nothing new since you last looked" : "\(fresh.count) new since you last looked"
    }

    private func pile(_ deck: [DeckItem], top: Int, in geo: GeometryProxy) -> some View {
        let area = geo.size
        let zone = CGSize(
            width: area.width - SpaceMetrics.margin * 2,
            height: max(140, area.height - max(150, captionHeight + Gap.md)))
        let topPost = post(of: deck[top])
        let pagesThrough = (topPost?.images.count ?? 0) > 1
        return ZStack(alignment: .top) {
            ZStack {
                ForEach(Array(deck.enumerated()), id: \.element.id) { i, item in
                    let rel = i - top
                    if rel >= -1 && rel <= 2 {
                        card(
                            item, rel: rel, zone: zone, areaHeight: area.height,
                            hasPrevious: top > 0, nudges: !pagesThrough
                        )
                        .zIndex(rel == -1 ? 10 : Double(5 - rel))
                    }
                }
            }
            .frame(width: area.width, height: zone.height)

            if top == 0, toss > 0 || refreshing {
                RefreshMark(pull: toss / Self.pullToRefresh, refreshing: refreshing)
            }

            caption(for: deck[top], isFirst: top == 0) { post in
                let pile = geo.frame(in: .global)
                let size = zone.fitting(model.pictures.printAspect(post.images[0]))
                lift(
                    post,
                    from: CGRect(
                        x: pile.midX - size.width / 2,
                        y: pile.minY + (zone.height - size.height) / 2,
                        width: size.width, height: size.height))
            }
            .padding(.horizontal, SpaceMetrics.margin)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                captionHeight = $0
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)

            HeartLayer(hearts: hearts)
        }
        .frame(width: area.width, height: area.height)
        .coordinateSpace(.named("pile"))
        .contentShape(Rectangle())
        .simultaneousGesture(pileDrag(deck, top: top))
        .simultaneousGesture(
            MagnifyGesture().onEnded { value in
                if value.magnification < 0.82 { setSpread(true) }
            })
    }

    @ViewBuilder
    private func card(
        _ item: DeckItem, rel: Int, zone: CGSize, areaHeight: CGFloat, hasPrevious: Bool,
        nudges: Bool
    ) -> some View {
        let spot = seat(
            rel: rel, id: item.id, areaHeight: areaHeight, hasPrevious: hasPrevious, nudges: nudges)
        Group {
            switch item {
            case .post(let id):
                if let post = model.post(id) {
                    postCard(post, rel: rel, zone: zone)
                }
            case .caughtUp:
                caughtUpCard(width: min(zone.width, 330))
            case .end:
                endCard(width: min(zone.width, 330))
                    .accessibilityAction(named: "Refresh") { refresh() }
            }
        }
        .frame(width: zone.width, height: zone.height)
        .seated(spot)
        .allowsHitTesting(rel == 0)
        .accessibilityHidden(rel != 0)
    }

    private func seat(
        rel: Int, id: String, areaHeight: CGFloat, hasPrevious: Bool, nudges: Bool
    ) -> Seat {
        let up = max(0, -toss)
        let down = max(0, toss)
        let rise = min(1, up / 260)
        let lean = Seat.lean(id)
        var seat = Seat()
        switch rel {
        case -1:
            let back = hasPrevious ? min(1, down / 240) : 0
            seat.offset.height = reduceMotion ? 0 : -areaHeight * 1.1 * (1 - back * 0.9)
            seat.turn = lean * 4 * Double(1 - back)
            seat.opacity = reduceMotion ? Double(back) : 1
        case 0:
            if falling != nil && falling == postID(id) {
                if reduceMotion {
                    seat.opacity = 0
                } else {
                    seat.offset.height = -areaHeight * 1.1
                    seat.turn = -9
                }
            } else {
                seat.offset.height = toss < 0 ? toss : toss * (hasPrevious ? 0.35 : 0.3)
                if refreshing && !hasPrevious { seat.offset.height += Gap.xxl }
                seat.offset.width = nudges ? slide : 0
                seat.turn = Double(min(up / 26, 12)) * (lean >= 0 ? 1 : -1)
                seat.scale = 1 - min(down / 1600, 0.06)
            }
        default:
            seat = .under(depth: rel, lean: lean, rise: rise)
        }
        return seat
    }

    private func postID(_ itemID: String) -> String { String(itemID.dropFirst(5)) }

    private func post(of item: DeckItem) -> SpacePost? {
        if case .post(let id) = item { return model.post(id) }
        return nil
    }

    @ViewBuilder
    private func postCard(_ post: SpacePost, rel: Int, zone: CGSize) -> some View {
        if post.unavailable || post.images.isEmpty {
            ghost(post)
                .frame(width: min(zone.width, 320))
        } else {
            let size = zone.fitting(model.pictures.printAspect(post.images[0]))
            let page = pages[post.id] ?? 0
            PrintStrip(
                images: post.images, page: page,
                pull: rel == 0 && post.images.count > 1 ? slide : 0, size: size
            )
            .overlay(alignment: .topLeading) {
                if rel == 0 && post.isNew {
                    Text("New")
                        .font(.spaceTiny)
                        .foregroundStyle(Ink.canvas)
                        .padding(.horizontal, Gap.sm).padding(.vertical, Gap.xs)
                        .background(Ink.paper, in: Capsule())
                        .padding(Gap.md)
                }
            }
            .overlay(alignment: .topTrailing) {
                if post.videos.contains(post.picture(on: page)) { VideoBadge().padding(Gap.md) }
            }
            .overlay(alignment: .bottom) {
                if post.images.count > 1 {
                    CarouselDots(count: post.images.count, index: page)
                        .padding(.bottom, Gap.md)
                }
            }
            .printFrame()
            .matchedGeometryEffect(id: post.id, in: table)
            .opacity(ui.lift?.postID == post.id ? 0 : 1)
            .overlay {
                GeometryReader { geo in
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            SpatialTapGesture(count: 2, coordinateSpace: .named("pile"))
                                .onEnded { love(post, at: $0.location) }
                                .exclusively(
                                    before: TapGesture().onEnded {
                                        lift(post, from: geo.frame(in: .global))
                                    })
                        )
                        .accessibilityElement()
                        .accessibilityLabel(spoken(post))
                        .accessibilityHint("Opens the post")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { lift(post, from: geo.frame(in: .global)) }
                        .accessibilityAction(named: "Like") { love(post) }
                        .accessibilityAction(named: "Next print") { advance() }
                        .accessibilityAction(named: "Previous print") { retreat() }
                        .accessibilityAction(named: "Refresh") { refresh() }
                }
            }
        }
    }

    private func spoken(_ post: SpacePost) -> String {
        var parts = [
            model.isMine(post)
                ? String(localized: "Photo by you")
                : String(localized: "Photo by \(model.spokenName(post.author))"),
            post.spokenAge,
        ]
        if post.images.count > 1 {
            parts.append(
                post.isVideo
                    ? String(localized: "\(post.images.count) photos and videos")
                    : String(localized: "\(post.images.count) photos"))
        } else if post.isVideo {
            parts.append(String(localized: "video"))
        }
        if !post.caption.isEmpty { parts.append(post.caption) }
        return parts.formatted(.list(type: .and, width: .narrow))
    }

    private func ghost(_ post: SpacePost) -> some View {
        VStack(spacing: Gap.md) {
            Image(systemName: "eye.slash")
                .font(.spaceIcon(.large))
                .foregroundStyle(Ink.faint)
            Text("This post is unavailable")
                .font(.spaceLabel)
                .foregroundStyle(Ink.dust)
            Text("\(model.plainName(post.author)) removed it or changed who can see it.")
                .font(.spaceWhisper)
                .foregroundStyle(Ink.faint)
                .multilineTextAlignment(.center)
        }
        .padding(Gap.lg)
        .frame(maxWidth: .infinity, minHeight: 150)
        .background {
            RoundedRectangle(cornerRadius: Corner.lg, style: .continuous)
                .strokeBorder(Ink.faint, style: StrokeStyle(lineWidth: 1.2, dash: [6, 6]))
        }
        .accessibilityElement(children: .combine)
    }

    private func caughtUpCard(width: CGFloat) -> some View {
        NoteCard(width: width) {
            Squiggle()
                .trim(from: 0, to: squiggle)
                .stroke(Ink.leaf, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .frame(width: 120, height: 14)
            CardText(
                title: "You're all caught up",
                note: "That was everything new. Earlier prints are underneath.")
            Button {
                advance()
            } label: {
                Text("Keep going")
                    .font(.spaceName)
                    .foregroundStyle(Ink.canvas)
                    .padding(.horizontal, Gap.xl)
                    .frame(height: 46)
                    .background(Ink.paper, in: Capsule())
            }
            .buttonStyle(.press)
            .padding(.top, Gap.xs)
        }
    }

    private func endCard(width: CGFloat) -> some View {
        NoteCard(width: width) {
            if model.posts.isEmpty {
                CardText(title: "No photos yet.", note: "Post one, or add a friend to see theirs.")
                HStack(spacing: Gap.md) {
                    CardAction(title: "Add a friend") {
                        Haptics.tap()
                        ui.adding = true
                    }
                    CardAction(title: "Post a photo", isMain: true) { compose() }
                }
                .padding(.top, Gap.xs)
            } else if model.feedFailed {
                LoadFailure(text: "Couldn't load earlier posts.") { await model.loadEarlierPosts() }
            } else if model.hasMore || !model.hasReadFeed {
                ProgressView().tint(Ink.dust)
            } else {
                CardText(
                    title: "That's everything",
                    note: "Space ends here, on purpose. Go and take a photo of something.")
                HStack(spacing: Gap.md) {
                    CardAction(title: "Back to the top") { jump(to: 0) }
                    CardAction(title: "New post", isMain: true) { compose() }
                }
                .padding(.top, Gap.xs)
            }
        }
    }

    @ViewBuilder
    private func caption(
        for item: DeckItem, isFirst: Bool, open: @escaping (SpacePost) -> Void
    ) -> some View {
        if let post = post(of: item), !post.unavailable, !post.images.isEmpty {
            VStack(alignment: .leading, spacing: Gap.md) {
                PileCaption(post: post, model: model) { open(post) }
                if isFirst && !taught {
                    HStack(spacing: Gap.xs) {
                        Image(systemName: "chevron.up")
                        Text("Flick the print up for the next one")
                    }
                    .font(.spaceSmall)
                    .foregroundStyle(Ink.faint)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                }
            }
            .id(post.id)
            .transition(.opacity.combined(with: .offset(y: 10)))
        }
    }

    private func pileDrag(_ deck: [DeckItem], top: Int) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($isDragging) { _, isDragging, _ in isDragging = true }
            .onChanged { value in
                if axis == nil {
                    let wide = abs(value.translation.width) > abs(value.translation.height)
                    axis = wide ? .horizontal : .vertical
                }
                if axis == .vertical {
                    toss = value.translation.height
                } else if let post = post(of: deck[top]), post.images.count > 1 {
                    slide = PrintStrip.resist(
                        value.translation.width, page: pages[post.id] ?? 0,
                        count: post.images.count)
                } else {
                    slide = value.translation.width * 0.12
                }
            }
            .onEnded { value in
                let locked = axis
                axis = nil
                if locked == .vertical {
                    let moved = value.translation.height
                    let flung = value.predictedEndTranslation.height
                    if (moved < -110 || flung < -460) && top < deck.count - 1 {
                        throwTop(deck, top: top)
                    } else if (moved > 110 || flung > 460) && top > 0 {
                        pullBack(top: top)
                    } else if moved > Self.pullToRefresh {
                        refresh()
                    } else {
                        if abs(moved) > 110 { Haptics.knock(0.5) }
                        withAnimation(.settle) { toss = 0 }
                    }
                } else if let post = post(of: deck[top]), post.images.count > 1 {
                    let page = pages[post.id] ?? 0
                    let next = PrintStrip.land(
                        page, count: post.images.count, moved: value.translation.width,
                        flung: value.predictedEndTranslation.width)
                    if next != page { Haptics.tick() }
                    withAnimation(.settle) {
                        pages[post.id] = next
                        slide = 0
                    }
                } else {
                    withAnimation(.settle) { slide = 0 }
                }
            }
    }

    private func throwTop(_ deck: [DeckItem], top: Int) {
        let next = deck[top + 1]
        if next == .caughtUp && !saidCaughtUp {
            saidCaughtUp = true
            Haptics.success()
        } else if next == .end {
            Haptics.knock(0.7)
        } else {
            Haptics.thud()
        }
        taught = true
        withAnimation(reduceMotion ? .fade : .toss) {
            index = top + 1
            toss = 0
        }
        if next == .caughtUp {
            squiggle = 0
            withAnimation(Self.drawSquiggle) { squiggle = 1 }
        }
    }

    private func pullBack(top: Int) {
        Haptics.tap()
        withAnimation(reduceMotion ? .fade : .lively) {
            index = top - 1
            toss = 0
        }
    }

    private func compose() {
        Haptics.tap()
        ui.composing = true
    }

    private func refresh() {
        Haptics.tap()
        withAnimation(.settle) {
            toss = 0
            refreshing = true
        }
        Task {
            await model.pullToRefresh()
            withAnimation(.settle) { refreshing = false }
        }
    }

    private func advance() {
        let deck = self.deck
        let top = min(index, deck.count - 1)
        if top < deck.count - 1 { throwTop(deck, top: top) }
    }

    private func retreat() {
        let top = min(index, deck.count - 1)
        if top > 0 { pullBack(top: top) }
    }

    private func jump(to target: Int) {
        guard target != index else { return }
        Haptics.tick()
        withAnimation(reduceMotion ? .fade : .lively) {
            index = target
            toss = 0
        }
        if deck.indices.contains(target), deck[target] == .caughtUp {
            squiggle = 0
            withAnimation(Self.drawSquiggle) { squiggle = 1 }
        }
    }

    private func lift(_ post: SpacePost, from frame: CGRect) {
        ui.openPost(post.id, in: model, from: frame, imageIndex: pages[post.id] ?? 0)
    }

    private func love(_ post: SpacePost, at point: CGPoint? = nil) {
        guard !model.isMine(post) else { return }
        if !post.liked { model.toggleLike(post.id) }
        Haptics.heart()
        if let point { hearts.pop(at: point) }
    }

    private func setSpread(_ value: Bool) {
        guard spread != value else { return }
        Haptics.tap()
        withAnimation(reduceMotion ? .fade : .lift) { spread = value }
    }

    private func drop(_ id: String?) {
        guard let id else { return }
        ui.droppedPostID = nil
        toss = 0
        slide = 0
        spread = false
        index = deck.firstIndex(of: .post(id)) ?? 0
        falling = id
        Task {
            try? await Task.sleep(for: .milliseconds(380))
            withAnimation(reduceMotion ? .fade : .lively) { falling = nil }
            try? await Task.sleep(for: .milliseconds(220))
            Haptics.success()
            ui.say(
                model.friends.isEmpty
                    ? String(localized: "Posted.")
                    : String(localized: "Posted to your \(model.friends.count) friends"),
                symbol: "checkmark.circle.fill", tint: Ink.leaf)
        }
    }

    private var tableView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Gap.lg) {
                if !fresh.isEmpty {
                    sectionLabel("New")
                    masonry(fresh)
                    HStack(spacing: Gap.md) {
                        Squiggle()
                            .stroke(Ink.leaf, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .frame(width: 72, height: 10)
                        Text("You're all caught up")
                            .font(.spaceLabel)
                            .foregroundStyle(Ink.dust)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Gap.md)
                    .accessibilityElement(children: .combine)
                }
                if !older.isEmpty {
                    sectionLabel("Earlier")
                    masonry(older)
                }
                Group {
                    if model.feedFailed {
                        LoadFailure(text: "Couldn't load earlier posts.") {
                            await model.loadEarlierPosts()
                        }
                    } else if model.hasMore || !model.hasReadFeed {
                        ProgressView().tint(Ink.dust)
                    } else {
                        Text("That's everything.")
                            .font(.spaceWhisper)
                            .foregroundStyle(Ink.faint)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, Gap.sm)
            }
            .padding(.horizontal, Gap.lg)
            .padding(.top, Gap.lg)
            .padding(.bottom, SpaceMetrics.barClearance)
        }
        .scrollIndicators(.hidden)
        .refreshable { await model.pullToRefresh() }
        .simultaneousGesture(
            MagnifyGesture().onEnded { value in
                if value.magnification > 1.2 { setSpread(false) }
            })
    }

    private func sectionLabel(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.spaceTitle)
            .foregroundStyle(Ink.paper)
            .padding(.leading, Gap.xs)
            .accessibilityAddTraits(.isHeader)
    }

    private func masonry(_ posts: [SpacePost]) -> some View {
        let columns = split(posts)
        return HStack(alignment: .top, spacing: Gap.md) {
            ForEach(0..<2, id: \.self) { column in
                LazyVStack(spacing: Gap.md) {
                    ForEach(columns[column]) { post in
                        tile(post)
                            .task { if isNearEnd(post) { await model.loadMore() } }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func isNearEnd(_ post: SpacePost) -> Bool {
        model.posts.suffix(6).contains { $0.id == post.id }
    }

    private func split(_ posts: [SpacePost]) -> [[SpacePost]] {
        var columns: [[SpacePost]] = [[], []]
        var heights: [CGFloat] = [0, 0]
        for post in posts {
            let column = heights[0] <= heights[1] ? 0 : 1
            columns[column].append(post)
            heights[column] +=
                post.images.first.map { 1 / model.pictures.printAspect($0) } ?? 0.75
        }
        return columns
    }

    @ViewBuilder
    private func tile(_ post: SpacePost) -> some View {
        if post.unavailable || post.images.isEmpty {
            ghost(post)
        } else {
            Picture(id: post.images[0])
                .aspectRatio(model.pictures.printAspect(post.images[0]), contentMode: .fit)
                .overlay(alignment: .bottom) {
                    LinearGradient(
                        colors: [.clear, Ink.scrim], startPoint: .center, endPoint: .bottom
                    )
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: Gap.sm) {
                        Face(person: post.author, size: 24)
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
                                .font(.spaceIcon(.small, weight: .bold))
                                .foregroundStyle(Ink.ember)
                        }
                    }
                    .padding(Gap.sm)
                }
                .overlay(alignment: .topTrailing) {
                    if post.videos.contains(post.images[0]) {
                        VideoBadge().padding(Gap.sm)
                    } else if post.images.count > 1 {
                        Image(systemName: "square.on.square.fill")
                            .font(.spaceIcon(.small, weight: .bold))
                            .foregroundStyle(Ink.onPhoto)
                            .shadow(radius: 3)
                            .padding(Gap.sm)
                    }
                }
                .clipShape(
                    RoundedRectangle(cornerRadius: Corner.lg, style: .continuous)
                )
                .matchedGeometryEffect(id: post.id, in: table)
                .opacity(ui.lift?.postID == post.id ? 0 : 1)
                .overlay {
                    GeometryReader { geo in
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { love(post) }
                            .onTapGesture {
                                ui.openPost(post.id, in: model, from: geo.frame(in: .global))
                            }
                            .accessibilityElement()
                            .accessibilityLabel(spoken(post))
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction {
                                ui.openPost(post.id, in: model, from: geo.frame(in: .global))
                            }
                    }
                }
                .contextMenu {
                    Button("Put on top of the pile", systemImage: "rectangle.stack") {
                        bringToTop(post)
                    }
                    if !model.isMine(post) {
                        Button(
                            post.liked ? "Unlike" : "Like",
                            systemImage: post.liked ? "heart.slash" : "heart"
                        ) {
                            model.toggleLike(post.id)
                        }
                    }
                }
        }
    }

    private func bringToTop(_ post: SpacePost) {
        if let position = deck.firstIndex(of: .post(post.id)) { index = position }
        toss = 0
        setSpread(false)
    }
}

enum DeckItem: Identifiable, Equatable {
    case post(String)
    case caughtUp
    case end

    var id: String {
        switch self {
        case .post(let id): "post-\(id)"
        case .caughtUp: "caught-up"
        case .end: "the-end"
        }
    }

    // The print in front stays in front when a refresh adds or removes others. At the top the
    // newest one takes its place, and at the end the first of the earlier posts that came in.
    static func place(of index: Int, from old: [DeckItem], to new: [DeckItem]) -> Int {
        guard index > 0, old.indices.contains(index) else { return index }
        guard old[index] == .end else { return new.firstIndex(of: old[index]) ?? index }
        return new.firstIndex(of: old[index - 1]).map { $0 + 1 } ?? index
    }
}

private struct RailMark: Identifiable, Equatable {
    let item: DeckItem
    var post: SpacePost?

    var id: String { item.id }
}

// A view of its own, so that a drag, which redraws the pile on every frame, leaves it alone.
private struct Rail: View, Equatable {
    let marks: [RailMark]
    let top: Int
    let model: SpaceModel
    let jump: (Int) -> Void

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.top == other.top && one.marks == other.marks
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: Gap.sm) {
                    ForEach(Array(marks.enumerated()), id: \.element.id) { index, mark in
                        face(mark, at: index)
                    }
                }
                .padding(.horizontal, SpaceMetrics.margin)
                .frame(height: 48)
            }
            .onChange(of: top) { _, now in
                withAnimation(.settle) { proxy.scrollTo(marks[now].id, anchor: .center) }
            }
        }
    }

    @ViewBuilder
    private func face(_ mark: RailMark, at index: Int) -> some View {
        let current = index == top
        switch mark.item {
        case .post:
            if let post = mark.post {
                Button {
                    jump(index)
                } label: {
                    Face(
                        person: post.author, size: current ? 36 : 26,
                        ring: current ? Ink.paper : .clear
                    )
                    .opacity(index < top ? 0.35 : 1)
                    .frame(minWidth: 34, minHeight: 44)
                }
                .buttonStyle(.press)
                .animation(.lively, value: current)
                .accessibilityLabel("Print by \(model.spokenName(post.author)), \(post.spokenAge)")
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        case .caughtUp:
            Squiggle(waves: 2)
                .stroke(
                    current ? Ink.leaf : Ink.faint,
                    style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                )
                .frame(width: 22, height: 8)
                .padding(.horizontal, Gap.xs)
                .opacity(index < top ? 0.5 : 1)
                .accessibilityLabel("Caught up")
        case .end:
            Circle()
                .fill(current ? Ink.paper : Ink.faint)
                .frame(width: 6, height: 6)
                .padding(.horizontal, Gap.xs)
                .accessibilityHidden(true)
        }
    }
}

struct Seat {
    var offset = CGSize.zero
    var scale: CGFloat = 1
    var turn = 0.0
    var dim = 0.0
    var opacity = 1.0

    static func lean(_ id: String) -> Double {
        let sum = id.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return Double(sum % 7 - 3) * 1.1 + 0.4
    }

    static func under(depth: Int, lean: Double, rise: CGFloat = 0) -> Seat {
        depth == 1
            ? Seat(
                offset: CGSize(width: 0, height: 16 * (1 - rise)), scale: 0.93 + 0.07 * rise,
                turn: lean * Double(1 - rise), dim: 0.12 * Double(1 - rise))
            : Seat(
                offset: CGSize(width: 0, height: 30 - 14 * rise), scale: 0.86 + 0.07 * rise,
                turn: -lean * 1.3, dim: 0.24 - 0.12 * Double(rise))
    }
}

extension View {
    func seated(_ seat: Seat) -> some View {
        brightness(-seat.dim)
            .scaleEffect(seat.scale)
            .rotationEffect(.degrees(seat.turn))
            .offset(seat.offset)
            .opacity(seat.opacity)
    }

    func printFrame(corner: CGFloat = Corner.xl) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        return clipShape(shape)
            .overlay { shape.strokeBorder(Ink.glass, lineWidth: 1) }
            .shadow(color: Ink.scrim, radius: 22, y: 14)
    }
}

extension CGSize {
    func fitting(_ aspect: CGFloat) -> CGSize {
        let width = min(width, height * aspect)
        return CGSize(width: width, height: width / aspect)
    }
}

private struct RefreshMark: View {
    private static let breathe = Animation.easeInOut(duration: 0.6)

    let pull: CGFloat
    let refreshing: Bool

    var body: some View {
        Squiggle()
            .trim(from: 0, to: refreshing ? 1 : min(pull, 1))
            .stroke(Ink.leaf, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            .frame(width: 72, height: 10)
            .phaseAnimator([1.0, refreshing ? 0.3 : 1.0]) { mark, opacity in
                mark.opacity(opacity)
            } animation: { _ in
                Self.breathe
            }
            .accessibilityHidden(true)
    }
}

private struct NoteCard<Content: View>: View {
    let width: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: Gap.lg) { content }
            .padding(Gap.xxl)
            .frame(width: width)
            .background(
                Ink.raised,
                in: RoundedRectangle(cornerRadius: Corner.xl, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: Corner.xl, style: .continuous)
                    .strokeBorder(Ink.line, lineWidth: 1)
            }
            .shadow(color: Ink.scrim, radius: 22, y: 14)
    }
}

private struct CardText: View {
    let title: LocalizedStringKey
    let note: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(.spaceTitle)
            .foregroundStyle(Ink.paper)
        Text(note)
            .font(.spaceProse)
            .foregroundStyle(Ink.dust)
            .multilineTextAlignment(.center)
    }
}

private struct CardAction: View {
    let title: LocalizedStringKey
    var isMain = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.spaceLabel)
                .foregroundStyle(isMain ? Ink.canvas : Ink.paper)
                .padding(.horizontal, Gap.lg)
                .frame(height: 46)
                .background(isMain ? Ink.paper : Ink.lifted, in: Capsule())
        }
        .buttonStyle(.press)
    }
}

private struct PileCaption: View {
    let post: SpacePost
    let model: SpaceModel
    let open: () -> Void
    @Environment(SpaceUI.self) private var ui

    var body: some View {
        let comments = model.commentCount(post)
        HStack(alignment: .top, spacing: Gap.md) {
            if model.friend(post.author.id) != nil {
                Button {
                    ui.openChat(post.author.id)
                } label: {
                    Face(person: post.author, size: 44)
                }
                .buttonStyle(.press)
                .accessibilityLabel("Message \(model.spokenName(post.author))")
            } else {
                Face(person: post.author, size: 44)
            }
            VStack(alignment: .leading, spacing: Gap.xs) {
                CaptionLines(
                    author: PersonName(person: post.author, model: model), age: post.age,
                    caption: post.caption)
                if comments > 0 {
                    Button(action: open) {
                        HStack(spacing: Gap.xs) {
                            Image(systemName: "bubble.left.fill")
                                .imageScale(.small)
                                .accessibilityHidden(true)
                            Text("\(comments) comments")
                        }
                        .font(.spaceSmall)
                        .foregroundStyle(Ink.dust)
                        .padding(.horizontal, Gap.md).padding(.vertical, Gap.lg)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.press)
                    .padding(.horizontal, -Gap.md).padding(.vertical, -Gap.lg)
                }
            }
            Spacer(minLength: 0)
            LikeMark(post: post, model: model)
        }
    }
}

struct CaptionLines: View {
    let author: PersonName
    let age: String
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Gap.sm) {
                author
                Text(age)
                    .font(.spaceSmall)
                    .foregroundStyle(Ink.dust)
            }
            if !caption.isEmpty {
                Text(caption)
                    .font(.spaceProse)
                    .foregroundStyle(Ink.paper)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct LikeHeart: View {
    let liked: Bool

    var body: some View {
        Image(systemName: liked ? "heart.fill" : "heart")
            .font(.spaceIcon(.large))
            .foregroundStyle(liked ? Ink.ember : Ink.paper)
            .symbolEffect(.bounce, value: liked)
            .frame(minWidth: 44, minHeight: 44)
    }
}

struct LikeMark: View {
    let post: SpacePost
    let model: SpaceModel

    var body: some View {
        if model.isMine(post) {
            HStack(spacing: Gap.xs) {
                Image(systemName: "heart.fill").foregroundStyle(Ink.faint)
                Text(post.likes, format: .number).foregroundStyle(Ink.dust)
            }
            .font(.spaceLabel)
            .frame(minHeight: 44)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(post.likes) likes")
        } else {
            Button {
                Haptics.tap()
                model.toggleLike(post.id)
            } label: {
                LikeHeart(liked: post.liked)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.press)
            .accessibilityLabel(post.liked ? "Unlike" : "Like")
        }
    }
}

struct PrintStrip: View {
    let images: [String]
    let page: Int
    var pull: CGFloat = 0
    var alignment = Alignment.center
    let size: CGSize

    var body: some View {
        let shown = CGFloat(min(max(page, 0), max(images.count - 1, 0)))
        HStack(spacing: 0) {
            ForEach(Array(images.enumerated()), id: \.offset) { index, id in
                Group {
                    if abs(CGFloat(index) - shown) <= 1 {
                        Picture(id: id, alignment: alignment)
                    } else {
                        Ink.raised
                    }
                }
                .frame(width: size.width, height: size.height)
            }
        }
        .offset(x: -shown * size.width + pull)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .clipped()
    }

    static func resist(_ pull: CGFloat, page: Int, count: Int) -> CGFloat {
        let pastStart = page <= 0 && pull > 0
        let pastEnd = page >= count - 1 && pull < 0
        return pastStart || pastEnd ? pull * 0.25 : pull
    }

    static func land(_ page: Int, count: Int, moved: CGFloat, flung: CGFloat) -> Int {
        if (moved < -60 || flung < -240) && page < count - 1 { return page + 1 }
        if (moved > 60 || flung > 240) && page > 0 { return page - 1 }
        return page
    }
}
