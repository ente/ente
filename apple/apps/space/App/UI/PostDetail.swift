import AVFoundation
import SwiftUI

// What stands under a post's caption, from top to bottom.
enum PostRow: Identifiable {
    case receipt(Int, String)
    case line
    case failure
    case quiet
    case comment(SpaceComment)

    var id: String {
        switch self {
        case .receipt(let index, _): "receipt \(index)"
        case .line: "line"
        case .failure: "failure"
        case .quiet: "quiet"
        case .comment(let comment): comment.id
        }
    }
}

@MainActor
@Observable
final class PostWords {
    var audience = Audience.friends
    var comment = ""
    var reply = ""
    // The replies sent from here, in the order they were sent.
    var receipts: [String] = []

    // Nothing below the line is an answer to what was said in private.
    func rows(under post: SpacePost, in model: SpaceModel) -> [PostRow] {
        var rows = receipts.enumerated().map { PostRow.receipt($0.offset, $0.element) }
        if !rows.isEmpty { rows.append(.line) }
        if model.commentsFailed(post.id) {
            rows.append(.failure)
        } else if model.commentCount(post) == 0 {
            rows.append(.quiet)
        }
        return rows + model.comments(post.id).map(PostRow.comment)
    }

    // Takes what is to be sent out of its field. A reply stays there once its reader is no friend.
    func take(for audience: Audience, on post: SpacePost, in model: SpaceModel) -> String? {
        let text = (audience == .friends ? comment : reply).trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !text.isEmpty, audience == .friends || model.friend(post.author.id) != nil
        else { return nil }
        if audience == .friends { comment = "" } else { reply = "" }
        return text
    }
}

struct PostDetail: View {
    let model: SpaceModel
    let lift: PostLift
    @Environment(SpaceUI.self) private var ui
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var shown = false
    @State private var closing = false
    @State private var immersed = false
    @State private var page: Int
    @State private var sink = CGSize.zero
    @State private var slide: CGFloat = 0
    @State private var axis: Axis?
    @GestureState private var isDragging = false
    @State private var words: PostWords
    @State private var lastComment = 0
    @State private var hearts = Hearts()
    @State private var confirmsRemoval = false
    @State private var video: PostVideo
    @FocusState private var writing: Bool

    init(
        model: SpaceModel, lift: PostLift, words: PostWords = PostWords(),
        video: PostVideo = PostVideo()
    ) {
        self.model = model
        self.lift = lift
        _page = State(initialValue: lift.imageIndex)
        _words = State(initialValue: words)
        _video = State(initialValue: video)
    }

    var body: some View {
        GeometryReader { geo in
            if let post = model.post(lift.postID), !post.unavailable, !post.images.isEmpty {
                content(post, in: geo)
            } else {
                Color.clear.onAppear { ui.lift = nil }
            }
        }
    }

    private func content(_ post: SpacePost, in geo: GeometryProxy) -> some View {
        @Bindable var words = words
        let rest = restRect(post, in: geo)
        let rect = heroRect(rest, origin: geo.frame(in: .global).origin)
        let down = max(sink.height, 0)
        let panelFade: Double = shown && !immersed ? Double(max(0, 1 - down / 160)) : 0
        let backdrop: Double = shown ? Double(1 - min(down / 500, 0.6)) : 0
        return ZStack(alignment: .topLeading) {
            (immersed ? Ink.pitch : Ink.canvas)
                .opacity(backdrop)
                .ignoresSafeArea()

            panel(post, top: rest.maxY)
                .opacity(panelFade)
                .offset(y: shown ? 0 : 36)
                .allowsHitTesting(shown && !immersed && !closing)

            hero(post, rect: rect)

            videoMarks(post, rect: rect)
                .opacity(shown && slide == 0 ? 1 : 0)
                .allowsHitTesting(shown && !closing)

            topBar(post)
                .opacity(shown ? Double(max(0, 1 - down / 120)) : 0)
                .allowsHitTesting(shown && !closing)

            HeartLayer(hearts: hearts)
        }
        .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        .coordinateSpace(.named("detail"))
        .onAppear {
            guard !shown else { return }
            Haptics.soft()
            withAnimation(reduceMotion ? .fade : .lift) { shown = true }
        }
        .confirmationDialog(
            "Remove this post?", isPresented: $confirmsRemoval, titleVisibility: .visible
        ) {
            Button("Remove for everyone", role: .destructive) { remove(post) }
            Button("Keep", role: .cancel) {}
        }
        .accessibilityAction(.escape) { close() }
        .accessibilityAddTraits(.isModal)
        .task { await model.loadComments(post.id) }
        .onChange(of: page) { video.close() }
        // iOS pauses the player and nothing would start it again.
        .onChange(of: scenePhase) { if scenePhase != .active { video.finish() } }
        .onLostDrag(isDragging, $axis) {
            sink = .zero
            slide = 0
        }
        .onDisappear { video.close() }
        .onReceive(
            NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)
        ) { _ in withAnimation(.fade) { video.finish() } }
        .keeping(.comment(postID: post.id), in: model, $words.comment)
        .keeping(.reply(postID: post.id), in: model, $words.reply)
    }

    private func restRect(_ post: SpacePost, in geo: GeometryProxy) -> CGRect {
        let full = geo.size
        if immersed {
            let key = post.picture(on: page)
            let aspect = model.pictures.aspect(key)
            var width = full.width
            var height = width / aspect
            if height > full.height {
                height = full.height
                width = height * aspect
            }
            return CGRect(
                x: (full.width - width) / 2, y: (full.height - height) / 2, width: width,
                height: height)
        }
        let width = full.width - 16
        let limit = full.height * (writing ? 0.26 : 0.48)
        let height = min(width / model.pictures.printAspect(post.images[0]), limit)
        return CGRect(x: 8, y: 58, width: width, height: height)
    }

    private func heroRect(_ rest: CGRect, origin: CGPoint) -> CGRect {
        guard shown else {
            if let from = lift.from, !reduceMotion {
                return from.offsetBy(dx: -origin.x, dy: -origin.y)
            }
            return rest.insetBy(dx: rest.width * 0.05, dy: rest.height * 0.05)
                .offsetBy(dx: 0, dy: 40)
        }
        let down = max(sink.height, 0)
        guard down > 0 else { return rest }
        let shrink = 1 - min(down / 900, 0.22)
        let width = rest.width * shrink
        let height = rest.height * shrink
        return CGRect(
            x: rest.midX - width / 2 + sink.width * 0.5, y: rest.midY - height / 2 + down,
            width: width, height: height)
    }

    private var flies: Bool { lift.from != nil && !reduceMotion }

    private func hero(_ post: SpacePost, rect: CGRect) -> some View {
        let corner = immersed ? 0 : Corner.xl
        return PrintStrip(images: post.images, page: page, pull: slide, size: rect.size)
            .overlay { if let player = video.player { VideoLayer(player: player) } }
            .overlay(alignment: .bottom) {
                if post.images.count > 1 {
                    CarouselDots(count: post.images.count, index: page)
                        .padding(.bottom, Gap.md)
                        .opacity(shown ? 1 : 0)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .shadow(color: Ink.scrim.opacity(immersed ? 0 : 1), radius: 22, y: 12)
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture(count: 2, coordinateSpace: .named("detail"))
                    .onEnded { love(post, at: $0.location) }
                    .exclusively(
                        before: TapGesture().onEnded {
                            if video.player == nil { toggleImmersed() } else { video.toggleSound() }
                        })
            )
            .simultaneousGesture(heroDrag(post))
            .accessibilityElement()
            .accessibilityLabel(spoken(post))
            .accessibilityAddTraits(.isImage)
            .accessibilityAction(named: "Like") { love(post, at: nil) }
            .accessibilityAdjustableAction { direction in
                turnPage(post, by: direction == .increment ? 1 : -1)
            }
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .opacity(shown || flies ? 1 : 0)
    }

    @ViewBuilder
    private func videoMarks(_ post: SpacePost, rect: CGRect) -> some View {
        let picture = post.picture(on: page)
        if video.player != nil {
            if video.hasSound {
                Button {
                    video.toggleSound()
                } label: {
                    GlassIcon(
                        symbol: video.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        size: 34
                    )
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.press)
                .accessibilityLabel(video.isMuted ? "Turn sound on" : "Turn sound off")
                .position(x: rect.maxX - Gap.xxl, y: rect.maxY - Gap.xxl)
            }
        } else if post.videos.contains(picture) {
            Group {
                if video.isLoading {
                    ProgressView().controlSize(.large).tint(Ink.onPhoto)
                } else {
                    Button {
                        Haptics.tap()
                        Task { await video.play(picture, from: model) }
                    } label: {
                        GlassIcon(symbol: "play.fill", size: 64)
                    }
                    .buttonStyle(.press)
                    .accessibilityLabel("Play")
                }
            }
            .position(x: rect.midX, y: rect.midY)
        }
    }

    private func heroDrag(_ post: SpacePost) -> some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .updating($isDragging) { _, isDragging, _ in isDragging = true }
            .onChanged { value in
                guard !closing else { return }
                if axis == nil {
                    let wide = abs(value.translation.width) > abs(value.translation.height)
                    axis = wide ? .horizontal : .vertical
                }
                if axis == .vertical {
                    let rise = value.translation.height
                    sink = CGSize(
                        width: value.translation.width, height: rise < 0 ? rise * 0.2 : rise)
                } else {
                    slide = PrintStrip.resist(
                        value.translation.width, page: page, count: post.images.count)
                }
            }
            .onEnded { value in
                guard !closing else { return }
                let locked = axis
                axis = nil
                if locked == .vertical {
                    let far = value.translation.height > 120
                    let fast = value.predictedEndTranslation.height > 520
                    if far || fast {
                        close()
                    } else {
                        withAnimation(.settle) { sink = .zero }
                    }
                } else {
                    let next = PrintStrip.land(
                        page, count: post.images.count, moved: value.translation.width,
                        flung: value.predictedEndTranslation.width)
                    if next != page { Haptics.tick() }
                    withAnimation(.settle) {
                        page = next
                        slide = 0
                    }
                }
            }
    }

    private func turnPage(_ post: SpacePost, by step: Int) {
        let next = min(max(page + step, 0), post.images.count - 1)
        guard next != page else { return }
        Haptics.tick()
        withAnimation(.settle) { page = next }
    }

    private func toggleImmersed() {
        writing = false
        withAnimation(reduceMotion ? .fade : .settle) { immersed.toggle() }
    }

    private func love(_ post: SpacePost, at point: CGPoint?) {
        guard !model.isMine(post) else { return }
        if !post.liked { model.toggleLike(post.id) }
        Haptics.heart()
        if let point { hearts.pop(at: point) }
    }

    private func spoken(_ post: SpacePost) -> String {
        var parts = [
            model.isMine(post)
                ? String(localized: "Photo by you")
                : String(localized: "Photo by \(model.spokenName(post.author))")
        ]
        if post.images.count > 1 {
            parts.append(String(localized: "\(page + 1) of \(post.images.count)"))
        }
        if post.videos.contains(post.picture(on: page)) { parts.append(String(localized: "video")) }
        return parts.formatted(.list(type: .and, width: .narrow))
    }

    private func close() {
        guard !closing else { return }
        closing = true
        writing = false
        Haptics.thud()
        withAnimation(
            reduceMotion ? .quick : .toss, completionCriteria: .logicallyComplete
        ) {
            shown = false
            immersed = false
            sink = .zero
            slide = 0
        } completion: {
            if ui.lift?.id == lift.id { ui.lift = nil }
        }
    }

    private func remove(_ post: SpacePost) {
        ui.lift = nil
        model.removePost(post.id)
        Haptics.thud()
        ui.say(String(localized: "Post removed"), symbol: "trash.fill", tint: Ink.dust)
    }

    private func topBar(_ post: SpacePost) -> some View {
        HStack(spacing: Gap.sm) {
            Button {
                close()
            } label: {
                GlassIcon(symbol: "chevron.down")
            }
            .buttonStyle(.press)
            .accessibilityLabel("Close")

            if !immersed {
                HStack(spacing: Gap.sm) {
                    Face(person: post.author, size: 30)
                    PersonName(person: post.author, model: model)
                    Text(post.age)
                        .font(.spaceSmall)
                        .foregroundStyle(Ink.dust)
                }
                .transition(.opacity)
            }

            Spacer(minLength: 0)

            if model.isMine(post) && !immersed {
                Menu {
                    Button("Remove post", systemImage: "trash", role: .destructive) {
                        confirmsRemoval = true
                    }
                } label: {
                    GlassIcon(symbol: "ellipsis")
                }
                .accessibilityLabel("More")
            }
        }
        .padding(.horizontal, Gap.sm)
        .padding(.top, Gap.xs)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func panel(_ post: SpacePost, top: CGFloat) -> some View {
        let rows = words.rows(under: post, in: model)
        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .top, spacing: Gap.md) {
                            if post.caption.isEmpty {
                                Text(post.isVideo ? "A short video." : "No caption.")
                                    .font(.spaceWhisper)
                                    .foregroundStyle(Ink.faint)
                            } else {
                                Text(post.caption)
                                    .font(.spaceProseLarge)
                                    .foregroundStyle(Ink.paper)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            // The heart is taller than a line of words, and a receipt hangs on the
                            // words.
                            LikeMark(post: post, model: model)
                                .padding(.bottom, words.receipts.isEmpty ? 0 : -Gap.lg)
                        }

                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            view(of: row, on: post)
                                .padding(.top, gap(above: index, in: rows))
                        }

                        Color.clear.frame(height: 1).padding(.top, Gap.xl).id("end")
                    }
                    .padding(.horizontal, SpaceMetrics.margin)
                    .padding(.top, Gap.lg)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollIndicators(.hidden)
                .onChange(of: lastComment) {
                    withAnimation(.settle) { proxy.scrollTo("end", anchor: .bottom) }
                }
                // Moves only when the new receipt is out of sight.
                .onChange(of: words.receipts.count) { before, now in
                    guard now > before else { return }
                    withAnimation(.lively) { proxy.scrollTo("receipt \(now - 1)") }
                }
            }
            composer(post)
                .padding(.bottom, Gap.md)
        }
        .padding(.top, top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func view(of row: PostRow, on post: SpacePost) -> some View {
        switch row {
        case .receipt(_, let text):
            receipt(text, to: post.author)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
        case .line:
            Rectangle().fill(Ink.glass).frame(height: 1).transition(.opacity)
        case .failure:
            LoadFailure(text: "Couldn't load comments.") { await model.loadComments(post.id) }
        case .quiet:
            Text("No comments yet.")
                .font(.spaceWhisper)
                .foregroundStyle(Ink.faint)
        case .comment(let comment):
            commentRow(comment, on: post)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func gap(above index: Int, in rows: [PostRow]) -> CGFloat {
        switch rows[index] {
        case .receipt: return Gap.sm
        case .line: return Gap.xl
        case .failure, .quiet, .comment:
            return index == 0 || rows[index - 1].id == PostRow.line.id ? Gap.xl : Gap.lg
        }
    }

    @ViewBuilder
    private func commentRow(_ comment: SpaceComment, on post: SpacePost) -> some View {
        if comment.canDelete && !comment.isSending {
            commentText(comment)
                .contentShape(Rectangle())
                .contextMenu {
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        withAnimation(.settle) { _ = model.deleteComment(comment.id, on: post.id) }
                    }
                }
        } else {
            commentText(comment)
        }
    }

    private func commentText(_ comment: SpaceComment) -> some View {
        CommentLine(
            author: PersonName(person: comment.author, model: model, font: .spaceLabel),
            text: comment.text
        )
        .accessibilityElement(children: .combine)
    }

    private func receipt(_ text: String, to person: SpacePerson) -> some View {
        Button {
            ui.openChat(person.id)
        } label: {
            PrivateReceipt(name: model.plainName(person), text: text)
        }
        .buttonStyle(.press)
        .accessibilityHint("Opens your conversation")
    }

    private func composer(_ post: SpacePost) -> some View {
        @Bindable var words = words
        let canReply = !model.isMine(post) && model.friend(post.author.id) != nil
        let mode: Audience = canReply ? words.audience : .friends
        return VStack(alignment: .leading, spacing: Gap.md) {
            if canReply {
                AudienceSwitch(audience: $words.audience)
            }
            AudienceField(
                text: mode == .friends ? $words.comment : $words.reply, audience: mode,
                prompt: mode == .friends
                    ? "Add a comment" : "Reply to \(post.author.name) privately",
                focus: $writing, send: { send(post, as: mode) })
        }
        .padding(.horizontal, Gap.md)
        .padding(.top, Gap.md)
        .background(alignment: .top) {
            Rectangle().fill(Ink.line).frame(height: 1)
        }
        .animation(.lively, value: mode)
        // What follows a private reply would otherwise be typed into the public comment.
        .onChange(of: canReply) {
            guard !canReply else { return }
            writing = false
            words.audience = .friends
        }
    }

    private func send(_ post: SpacePost, as mode: Audience) {
        guard let text = words.take(for: mode, on: post, in: model) else { return }
        if mode == .onlyYou {
            let sending = model.send(
                post.author.id, text,
                SpaceQuote(postID: post.id, index: page, picture: post.picture(on: page)))
            Haptics.success()
            writing = false
            withAnimation(.lively) { words.receipts.append(text) }
            ui.say(
                String(localized: "Sent privately to \(model.plainName(post.author))"),
                symbol: "lock.fill", tint: Ink.violet, chat: post.author.id)
            Task {
                guard await sending?.value == false,
                    let failed = words.receipts.lastIndex(of: text)
                else { return }
                withAnimation(.settle) { _ = words.receipts.remove(at: failed) }
            }
        } else {
            Haptics.tap()
            // A list that is at its end stays where it is until the comment has its place.
            withAnimation(.lively) {
                _ = model.addComment(post.id, text)
            } completion: {
                lastComment += 1
            }
        }
    }
}

struct PrivateReceipt: View {
    let name: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: Gap.md) {
            Image(systemName: "lock.fill")
                .font(.spaceIcon(.small, weight: .bold))
                .foregroundStyle(Ink.violet)
                .padding(.top, Gap.xs)
            VStack(alignment: .leading, spacing: Gap.hair) {
                Text("You replied privately to \(name)")
                    .font(.spaceSmall)
                    .foregroundStyle(Ink.violet)
                Text(text)
                    .font(.spaceProse)
                    .foregroundStyle(Ink.paper)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.spaceIcon(.small, weight: .bold))
                .foregroundStyle(Ink.dust)
                .padding(.top, Gap.xs)
        }
        .padding(Gap.lg)
        .background(
            Ink.violet.wash,
            in: RoundedRectangle(cornerRadius: Corner.md, style: .continuous)
        )
    }
}

struct AudienceSwitch: View {
    @Binding var audience: Audience
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 0) {
            segment(.friends, "Comment")
            segment(.onlyYou, "Private reply")
        }
        .padding(Gap.hair)
        .background(Ink.lifted, in: Capsule())
    }

    private func segment(_ value: Audience, _ title: LocalizedStringKey) -> some View {
        let selected = audience == value
        return Button {
            guard !selected else { return }
            Haptics.tick()
            withAnimation(.lively) { audience = value }
        } label: {
            HStack(spacing: Gap.xs) {
                Image(systemName: value.symbol).imageScale(.small)
                Text(title)
            }
            .font(.spaceLabel)
            .foregroundStyle(selected ? value.onTint : Ink.dust)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background {
                if selected {
                    Capsule().fill(value.tint)
                        .matchedGeometryEffect(id: "pill", in: pill)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
