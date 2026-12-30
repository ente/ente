import AVFoundation
import EnteComponents
import SwiftUI

private struct ReactionGroup: Identifiable {
    let emoji: String
    let count: Int
    let mine: Bool
    var id: String { emoji }
}

private func commentReactionGroups(_ reactions: [CommentReaction]) -> [ReactionGroup] {
    let ownEmoji = reactions.first(where: \.mine)?.emoji
    var order: [String] = []
    var counts: [String: Int] = [:]
    for reaction in reactions where !reaction.mine {
        if counts[reaction.emoji] == nil { order.append(reaction.emoji) }
        counts[reaction.emoji, default: 0] += 1
    }
    if let ownEmoji {
        if counts[ownEmoji] == nil { order.append(ownEmoji) }
        counts[ownEmoji, default: 0] += 1
    }
    return order.map { emoji in
        ReactionGroup(emoji: emoji, count: counts[emoji, default: 0], mine: emoji == ownEmoji)
    }
}

private func orderedCommentReactions(_ reactions: [CommentReaction]) -> [CommentReaction] {
    let ownFirst = reactions.sorted { ($0.mine ? 1 : 0) > ($1.mine ? 1 : 0) }
    var order: [String] = []
    var groups: [String: [CommentReaction]] = [:]
    for reaction in ownFirst {
        if groups[reaction.emoji] == nil { order.append(reaction.emoji) }
        groups[reaction.emoji, default: []].append(reaction)
    }
    return order.flatMap { groups[$0] ?? [] }
}

struct PostDetail: View {
    let model: SpaceModel
    let link: SpaceModel.PostLink
    @Environment(SpaceUI.self) private var ui
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var page: Int
    @State private var immersed = false
    @State private var audience = Audience.friends
    @State private var commentText = ""
    @State private var replyText = ""
    @State private var receipts: [String] = []
    @State private var heartPop = 0
    @State private var confirmsRemoval = false
    @State private var reactionsCommentID: String?
    @State private var pickingEmojiCommentID: String?
    @State private var video = PostVideo()
    @FocusState private var writing: Bool

    init(model: SpaceModel, link: SpaceModel.PostLink) {
        self.model = model
        self.link = link
        _page = State(initialValue: link.page)
    }

    var body: some View {
        Group {
            if let post = model.post(link.postID), post.isShowable {
                content(post)
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
        .background((immersed ? Color.black : Ink.canvas).ignoresSafeArea())
        .presentationBackground(immersed ? Color.black : Ink.canvas)
        .presentationCornerRadius(Corner.xl)
        .presentationDragIndicator(.visible)
        .overlay(alignment: .top) { ToastLayer() }
    }

    private func content(_ post: Post) -> some View {
        let canReply = !model.isMine(post) && model.friend(post.author.id) != nil
        let reactionsComment = reactionsCommentID.flatMap { id in
            model.comments(post.id).first { $0.id == id && !$0.reactions.isEmpty }
        }
        let pickingComment = pickingEmojiCommentID.flatMap { id in
            model.comments(post.id).first { $0.id == id && !model.isSendingComment(id) }
        }
        return VStack(spacing: 0) {
            topBar(post)
            if immersed {
                Spacer(minLength: 0)
                mediaCarousel(post, fullHeight: true)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Gap.lg) {
                        mediaCarousel(post, fullHeight: false)
                            .padding(.horizontal, Gap.sm)
                        details(post, canReply: canReply)
                            .padding(.horizontal, SpaceMetrics.margin)
                    }
                    .padding(.bottom, Gap.xl)
                }
                .scrollDismissesKeyboard(.interactively)
                composer(post, canReply: canReply)
            }
        }
        .confirmationDialog(
            Strings.removePostTitle, isPresented: $confirmsRemoval, titleVisibility: .visible
        ) {
            Button(Strings.removeForEveryone, role: .destructive) { remove(post) }
            Button(Strings.keep, role: .cancel) {}
        }
        .sheet(
            isPresented: Binding(
                get: { reactionsComment != nil },
                set: { if !$0 { reactionsCommentID = nil } })
        ) {
            if let comment = reactionsComment {
                CommentReactionsSheet(
                    comment: comment,
                    model: model,
                    canRemoveAny: model.isMine(post)
                ) { actorID in
                    _ = model.removeCommentReaction(
                        by: actorID, from: comment.id, on: post.id)
                }
            }
        }
        .onChange(of: reactionsComment == nil) {
            if reactionsComment == nil { reactionsCommentID = nil }
        }
        .sheet(
            isPresented: Binding(
                get: { pickingComment != nil },
                set: { if !$0 { pickingEmojiCommentID = nil } })
        ) {
            if let comment = pickingComment {
                EmojiPickerSheet(
                    currentEmoji: comment.reactions.first(where: \.mine)?.emoji
                ) { emoji in
                    withAnimation(.pop) {
                        _ = model.reactToComment(comment.id, on: post.id, emoji: emoji)
                    }
                }
            }
        }
        .onChange(of: pickingComment == nil) {
            if pickingComment == nil { pickingEmojiCommentID = nil }
        }
        .task { await model.loadComments(post.id) }
        .onChange(of: page) { video.close() }
        .onChange(of: scenePhase) { if scenePhase != .active { video.finish() } }
        .onDisappear { video.close() }
        .onReceive(
            NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)
        ) { _ in withAnimation(.fade) { video.finish() } }
        .keeping(.comment(postID: post.id), in: model, $commentText)
        .keeping(.reply(postID: post.id), in: model, $replyText)
    }

    private func topBar(_ post: Post) -> some View {
        HStack(spacing: Gap.sm) {
            Button {
                dismiss()
            } label: {
                GlassIcon(symbol: "chevron.down")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Strings.close)

            if !immersed {
                HStack(spacing: Gap.sm) {
                    Face(person: post.author, size: 30)
                    PersonName(person: post.author, model: model)
                    Text(post.age).font(.spaceSmall).foregroundStyle(Ink.dust)
                }
            }

            Spacer(minLength: 0)

            if model.isMine(post) && !immersed {
                Menu {
                    Button(Strings.removePost, systemImage: "trash", role: .destructive) {
                        confirmsRemoval = true
                    }
                } label: {
                    GlassIcon(symbol: "ellipsis")
                }
                .accessibilityLabel(Strings.more)
            }
        }
        .padding(.horizontal, Gap.sm)
        .padding(.top, Gap.lg)
        .padding(.bottom, Gap.xs)
    }

    private func mediaCarousel(_ post: Post, fullHeight: Bool) -> some View {
        let aspect = model.pictures.printAspect(post.photo(at: page).picture)
        return ZStack {
            TabView(selection: $page) {
                ForEach(Array(post.photos.enumerated()), id: \.offset) { index, photo in
                    Picture(id: photo.picture)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .aspectRatio(aspect, contentMode: fullHeight ? .fit : .fill)
            .frame(maxHeight: fullHeight ? .infinity : 420)
            .overlay { if let player = video.player { VideoLayer(player: player) } }
            .overlay(alignment: .bottom) {
                if post.photos.count > 1 {
                    CarouselDots(count: post.photos.count, index: page).padding(.bottom, Gap.md)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: immersed ? 0 : Corner.xl, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { love(post) }
            .onTapGesture {
                if video.player != nil {
                    video.toggleSound()
                } else {
                    writing = false
                    withAnimation(.settle) { immersed.toggle() }
                }
            }

            videoOverlay(post)
            HeartPop(trigger: heartPop)
        }
    }

    @ViewBuilder private func videoOverlay(_ post: Post) -> some View {
        let photo = post.photo(at: page)
        if video.player != nil {
            if video.hasSound {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            video.toggleSound()
                        } label: {
                            GlassIcon(
                                symbol: video.isMuted
                                    ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                size: 36)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            video.isMuted ? Strings.turnSoundOn : Strings.turnSoundOff
                        )
                        .padding(Gap.md)
                    }
                }
            }
        } else if photo.video {
            if video.isLoading {
                ProgressView().controlSize(.large).tint(Ink.onPhoto)
            } else {
                Button {
                    Haptics.tap()
                    Task { await video.play(photo.picture, from: model) }
                } label: {
                    GlassIcon(symbol: "play.fill", size: 64)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Strings.play)
            }
        }
    }

    private func details(_ post: Post, canReply: Bool) -> some View {
        VStack(alignment: .leading, spacing: Gap.lg) {
            HStack(alignment: .top, spacing: Gap.md) {
                if let caption = post.caption, !caption.isEmpty {
                    Text(caption).font(.spaceProseLarge).foregroundStyle(Ink.paper)
                }
                Spacer(minLength: 0)
                LikeMark(post: post, model: model)
            }

            if !receipts.isEmpty {
                VStack(spacing: Gap.sm) {
                    ForEach(Array(receipts.enumerated()), id: \.offset) { _, text in
                        Button {
                            dismiss()
                            ui.openChat(post.author.id)
                        } label: {
                            PrivateReceipt(name: model.plainName(post.author), text: text)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Rectangle().fill(Ink.line).frame(height: 1)
            }

            let comments = model.comments(post.id)
            if model.commentsFailed(post.id) {
                LoadFailure(text: Strings.couldntLoadComments) { await model.loadComments(post.id) }
            } else if model.commentCount(post) == 0 && comments.isEmpty {
                Text(Strings.noCommentsYet).font(.spaceWhisper).foregroundStyle(Ink.faint)
            } else {
                ForEach(comments) { comment in
                    CommentRow(
                        comment: comment,
                        model: model,
                        isSending: model.isSendingComment(comment.id),
                        onReact: { emoji in
                            _ = model.reactToComment(comment.id, on: post.id, emoji: emoji)
                        },
                        onMore: { pickingEmojiCommentID = comment.id },
                        onShowReactions: { reactionsCommentID = comment.id },
                        onDelete: {
                            withAnimation(.settle) {
                                _ = model.deleteComment(comment.id, on: post.id)
                            }
                        })
                }
            }
        }
    }

    private func composer(_ post: Post, canReply: Bool) -> some View {
        let mode: Audience = canReply ? audience : .friends
        return VStack(alignment: .leading, spacing: Gap.md) {
            if canReply {
                SegmentedPill(
                    selection: $audience,
                    options: [
                        .init(
                            value: .friends, title: Strings.comment,
                            symbol: Audience.friends.symbol,
                            tint: Audience.friends.tint, onTint: Audience.friends.onTint),
                        .init(
                            value: .onlyYou, title: Strings.privateReply,
                            symbol: Audience.onlyYou.symbol,
                            tint: Audience.onlyYou.tint, onTint: Audience.onlyYou.onTint),
                    ])
            }
            AudienceField(
                text: mode == .friends ? $commentText : $replyText,
                audience: mode,
                prompt: mode == .friends
                    ? Strings.addAComment : Strings.replyPrivatelyTo(post.author.displayName),
                focus: $writing,
                send: { send(post, as: mode) })
        }
        .padding(.horizontal, Gap.md)
        .padding(.vertical, Gap.md)
        .background(alignment: .top) { Rectangle().fill(Ink.line).frame(height: 1) }
        .onChange(of: canReply) {
            if !canReply {
                writing = false
                audience = .friends
            }
        }
    }

    private func send(_ post: Post, as mode: Audience) {
        let raw = mode == .friends ? commentText : replyText
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if mode == .onlyYou {
            guard model.friend(post.author.id) != nil else { return }
            replyText = ""
            let quote = Quote(post: post.id, picture: post.photo(at: page).picture)
            let sending = model.send(post.author.id, text, quote)
            Haptics.success()
            writing = false
            withAnimation(.lively) { receipts.append(text) }
            ui.say(
                Strings.sentPrivatelyTo(model.plainName(post.author)),
                symbol: "lock.fill", tint: Ink.violet, chat: post.author.id)
            Task {
                guard await sending?.value == false, let i = receipts.lastIndex(of: text) else {
                    return
                }
                withAnimation(.settle) { _ = receipts.remove(at: i) }
            }
        } else {
            commentText = ""
            Haptics.tap()
            withAnimation(.lively) { _ = model.addComment(post.id, text) }
        }
    }

    private func love(_ post: Post) {
        guard !model.isMine(post) else { return }
        if !post.liked { model.toggleLike(post.id) }
        Haptics.heart()
        heartPop += 1
    }

    private func remove(_ post: Post) {
        dismiss()
        model.removePost(post.id)
        Haptics.thud()
        ui.say(Strings.postRemoved, symbol: "trash.fill", tint: Ink.dust)
    }
}

private struct PrivateReceipt: View {
    let name: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: Gap.md) {
            Image(systemName: "lock.fill").foregroundStyle(Ink.violet).padding(.top, Gap.xs)
            VStack(alignment: .leading, spacing: Gap.hair) {
                Text(Strings.youRepliedPrivatelyTo(name)).font(.spaceSmall).foregroundStyle(
                    Ink.violet)
                Text(text).font(.spaceProse).foregroundStyle(Ink.paper).multilineTextAlignment(
                    .leading)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Ink.dust)
        }
        .padding(Gap.lg)
        .background(
            Ink.violet.wash, in: RoundedRectangle(cornerRadius: Corner.md, style: .continuous))
    }
}

private struct CommentRow: View {
    let comment: Comment
    let model: SpaceModel
    let isSending: Bool
    let onReact: (String) -> Void
    let onMore: () -> Void
    let onShowReactions: () -> Void
    let onDelete: () -> Void

    var body: some View {
        let ownEmoji = comment.reactions.first(where: \.mine)?.emoji
        let groups = commentReactionGroups(comment.reactions)
        let header = HStack(alignment: .top, spacing: Gap.md) {
            Face(person: comment.author, size: 32)
            VStack(alignment: .leading, spacing: Gap.hair) {
                PersonName(person: comment.author, model: model, font: .spaceLabel)
                Text(comment.text).font(.spaceProse).foregroundStyle(Ink.paper)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if !isSending {
                Menu {
                    ReactionMenuContent(ownEmoji: ownEmoji, onReact: onReact, onMore: onMore)
                } label: {
                    Image(systemName: "face.smiling")
                        .font(.system(size: 18))
                        .foregroundStyle(Ink.faint)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Strings.react)
            }
        }
        VStack(alignment: .leading, spacing: Gap.xs) {
            if isSending {
                header
            } else {
                header
                    .contentShape(Rectangle())
                    .contextMenu {
                        ReactionMenuContent(ownEmoji: ownEmoji, onReact: onReact, onMore: onMore)
                        if comment.canDelete {
                            Button(
                                Strings.delete, systemImage: "trash", role: .destructive,
                                action: onDelete)
                        }
                    }
            }
            if !groups.isEmpty {
                ReactionFlow(spacing: 6) {
                    ForEach(groups) { group in
                        HStack(spacing: 6) {
                            Text(group.emoji).font(.system(size: 16))
                            Text(group.count, format: .number)
                                .font(.spaceSmall.monospacedDigit())
                                .foregroundStyle(group.mine ? Ink.leaf : Ink.dust)
                        }
                        .padding(.horizontal, 10)
                        .frame(minHeight: 30)
                        .background(group.mine ? Ink.leaf.wash : Ink.lifted, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(
                                group.mine ? Ink.leaf.edge : Ink.line, lineWidth: 1)
                        }
                        .contentShape(Capsule())
                        .onTapGesture {
                            guard !isSending else { return }
                            Haptics.tap()
                            withAnimation(.pop) { onReact(group.emoji) }
                        }
                        .onLongPressGesture {
                            guard !isSending else { return }
                            Haptics.thud()
                            onShowReactions()
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(
                            Strings.reactionCount(group.emoji, count: group.count)
                        )
                        .accessibilityAddTraits(group.mine ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction {
                            guard !isSending else { return }
                            Haptics.tap()
                            withAnimation(.pop) { onReact(group.emoji) }
                        }
                        .accessibilityAction(named: Strings.reactions) {
                            guard !isSending else { return }
                            onShowReactions()
                        }
                    }
                }
                .padding(.leading, 32 + Gap.md)
            }
        }
    }
}

private struct ReactionFlow: Layout {
    var spacing: CGFloat = Gap.xs

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

private struct CommentReactionsSheet: View {
    let comment: Comment
    let model: SpaceModel
    let canRemoveAny: Bool
    let onRemove: (String) -> Void

    var body: some View {
        let items = orderedCommentReactions(comment.reactions)
        ScrollView {
            VStack(alignment: .leading, spacing: Gap.xl) {
                Text(Strings.reactions).font(.spaceTitle).foregroundStyle(Ink.paper)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: Gap.md) {
                    ForEach(items) { reaction in
                        HStack(spacing: Gap.md) {
                            Face(person: reaction.actor, size: 36)
                            PersonName(person: reaction.actor, model: model, font: .spaceLabel)
                            Spacer(minLength: 0)
                            if reaction.mine || canRemoveAny {
                                ActionButton(
                                    Strings.remove, variant: .secondary, size: .small,
                                    density: .compact
                                ) {
                                    Haptics.tap()
                                    onRemove(reaction.actor.id)
                                }
                                .accessibilityLabel(
                                    Strings.removeReactionBy(model.spokenName(reaction.actor)))
                            }
                            Text(reaction.emoji)
                                .font(.system(size: 22))
                                .frame(width: 32)
                        }
                    }
                }
            }
            .padding(SpaceMetrics.margin)
            .padding(.top, Gap.lg)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Ink.raised.ignoresSafeArea())
        .presentationBackground(Ink.raised)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
