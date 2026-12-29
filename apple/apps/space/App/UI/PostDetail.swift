import AVFoundation
import SwiftUI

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
    }

    private func content(_ post: Post) -> some View {
        let canReply = !model.isMine(post) && model.friend(post.author.id) != nil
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
        .padding(.vertical, Gap.xs)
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
                } else {
                    Text(post.isVideo ? Strings.aShortVideo : Strings.noCaption)
                        .font(.spaceWhisper)
                        .foregroundStyle(Ink.faint)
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
                    let row = HStack(alignment: .top, spacing: Gap.md) {
                        Face(person: comment.author, size: 32)
                        VStack(alignment: .leading, spacing: Gap.hair) {
                            PersonName(person: comment.author, model: model, font: .spaceLabel)
                            Text(comment.text).font(.spaceProse).foregroundStyle(Ink.paper)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    if comment.canDelete && !model.isSendingComment(comment.id) {
                        row.contextMenu {
                            Button(Strings.delete, systemImage: "trash", role: .destructive) {
                                withAnimation(.settle) {
                                    _ = model.deleteComment(comment.id, on: post.id)
                                }
                            }
                        }
                    } else {
                        row
                    }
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
