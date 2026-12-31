import SwiftUI

private struct ReadMarker: Equatable {
    let latestIncomingID: String?
    let reactedOutgoing: [String]
}

struct ChatScreen: View {
    let model: SpaceModel
    let friendID: String
    @State private var draft = ""
    @State private var leaving = false
    @State private var atTop = false
    @State private var openingPage: Int?
    @State private var pickingEmojiMessageID: String?
    @FocusState private var focused: Bool
    @Environment(SpaceUI.self) private var ui
    @Environment(\.scenePhase) private var scenePhase

    private var isActive: Bool { scenePhase == .active }

    var body: some View {
        Group {
            if let friend = model.friend(friendID) {
                thread(friend)
            } else {
                Text(Strings.conversationGone)
                    .font(.spaceWhisper)
                    .foregroundStyle(Ink.dust)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Ink.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    }

    private func stopReading() {
        openingPage = nil
        model.cancelReceiptCheck(friendID)
    }

    private func thread(_ friend: Person) -> some View {
        let messages = model.messages(friendID)
        let pickingMessage = pickingEmojiMessageID.flatMap { id in
            messages.first { $0.id == id && !$0.mine }
        }
        let synced = openingPage.map { model.messagePageVersion(friendID) > $0 } ?? false
        let readMarker = ReadMarker(
            latestIncomingID: messages.last(where: { !$0.mine })?.id,
            reactedOutgoing: messages.compactMap { message in
                message.mine ? message.reaction.map { "\(message.id):\($0)" } : nil
            })
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: Gap.xs) {
                    if model.earlierFailed(friendID) {
                        LoadFailure(text: Strings.couldntLoadMessages) {
                            await model.loadEarlier(friendID)
                        }
                    } else if model.hasEarlier(friendID) {
                        ProgressView().tint(Ink.dust)
                            .frame(minHeight: 44)
                            .onAppear { atTop = true }
                            .onDisappear { atTop = false }
                            .task(id: atTop ? model.earlierCursor(friendID) : nil) {
                                if atTop { await model.loadEarlier(friendID) }
                            }
                    } else {
                        VStack(spacing: Gap.sm) {
                            Face(person: friend, size: 76)
                            PersonName(person: friend, model: model, font: .spaceTitle)
                            if !model.isNamesake(friend) {
                                Text(verbatim: "@\(friend.username)").font(.spaceProse)
                                    .foregroundStyle(Ink.dust)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Gap.xl)
                    }

                    if model.messagesFailed(friendID) {
                        LoadFailure(text: Strings.couldntLoadMessages) {
                            await model.loadMessages(friendID)
                        }
                    } else if model.isLoadingMessages(friendID) {
                        ProgressView().tint(Ink.dust).padding(.top, Gap.xl)
                    }

                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        let follows = index > 0 && messages[index - 1].mine == message.mine
                        ChatBubble(
                            message: message, friendID: friendID,
                            friendName: model.spokenName(friend), model: model,
                            onDoubleTap: message.mine
                                ? nil
                                : {
                                    if message.reaction == nil {
                                        Haptics.heart()
                                    } else {
                                        Haptics.tap()
                                    }
                                    withAnimation(.pop) {
                                        _ = model.toggleHeart(message.id, from: friendID)
                                    }
                                },
                            onReact: message.mine
                                ? nil
                                : { emoji in
                                    _ = model.reactToMessage(
                                        message.id, from: friendID, emoji: emoji)
                                },
                            onMore: message.mine
                                ? nil : { pickingEmojiMessageID = message.id }
                        )
                        .padding(.top, follows ? 0 : Gap.md)
                        .id(message.id)
                    }
                }
                .padding(.horizontal, Gap.md)
                .padding(.bottom, Gap.lg)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: synced ? readMarker : nil) {
                if isActive && synced { model.markRead(friendID) }
            }
            .onChange(of: messages.last?.id) { before, now in
                guard before != nil, let now else { return }
                withAnimation(.lively) { proxy.scrollTo(now, anchor: .bottom) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { composer(friend) }
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: Gap.sm) {
                    Face(person: friend, size: 30)
                    PersonName(person: friend, model: model)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.thud()
                    model.poke(friendID)
                    ui.sayPoked(friend, in: model)
                } label: {
                    Image(systemName: "hand.wave.fill").foregroundStyle(Ink.violet)
                }
                .accessibilityLabel(Strings.pokeFriend(model.spokenName(friend)))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(
                        Strings.removeFriend, systemImage: "person.badge.minus", role: .destructive
                    ) {
                        leaving = true
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel(Strings.more)
                .confirmationDialog(
                    Strings.removeFriendTitle(model.plainName(friend)), isPresented: $leaving,
                    titleVisibility: .visible
                ) {
                    Button(Strings.remove, role: .destructive) {
                        Haptics.thud()
                        ui.path = []
                        ui.tab = .friends
                        Task {
                            try? await Task.sleep(for: .milliseconds(400))
                            withAnimation(.settle) { _ = model.unfriend(friendID) }
                        }
                    }
                    Button(Strings.cancel, role: .cancel) {}
                } message: {
                    Text(Strings.removeFriendBody)
                }
            }
        }
        .task(id: isActive) {
            guard isActive else {
                stopReading()
                return
            }
            openingPage = model.messagePageVersion(friendID)
            while !Task.isCancelled {
                await model.loadMessages(friendID)
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .onDisappear(perform: stopReading)
        .keeping(.message(friendID: friendID), in: model, $draft)
        .sheet(
            isPresented: Binding(
                get: { pickingMessage != nil },
                set: { if !$0 { pickingEmojiMessageID = nil } })
        ) {
            if let message = pickingMessage {
                EmojiPickerSheet(currentEmoji: message.reaction) { emoji in
                    withAnimation(.pop) {
                        _ = model.reactToMessage(message.id, from: friendID, emoji: emoji)
                    }
                }
            }
        }
        .onChange(of: pickingMessage == nil) {
            if pickingMessage == nil { pickingEmojiMessageID = nil }
        }
    }

    private func composer(_ friend: Person) -> some View {
        AudienceField(
            text: $draft, audience: .onlyYou, prompt: Strings.messageFriend(friend.displayName),
            focus: $focused
        ) {
            Haptics.tap()
            let text = draft
            draft = ""
            withAnimation(.lively) { _ = model.send(friendID, text, nil) }
        }
        .padding(.horizontal, Gap.md)
        .padding(.vertical, Gap.sm)
        .background(.ultraThinMaterial)
    }
}

private struct ChatBubble: View {
    let message: Message
    let friendID: String
    let friendName: String
    let model: SpaceModel
    let onDoubleTap: (() -> Void)?
    let onReact: ((String) -> Void)?
    let onMore: (() -> Void)?
    @Environment(SpaceUI.self) private var ui
    @State private var opening = false

    private var mine: Bool { message.mine }

    var body: some View {
        VStack(alignment: mine ? .trailing : .leading, spacing: Gap.xs) {
            if let quote = message.quote {
                if let picture = quote.picture, !model.pictures.gone.contains(picture) {
                    let aspect = model.pictures.printAspect(picture)
                    let width: CGFloat = aspect > 1 ? 188 : 144
                    Button {
                        Task {
                            opening = true
                            await ui.openPost(
                                quotedIn: quote, showing: picture,
                                by: mine ? friendID : model.me.id, from: friendID, in: model)
                            opening = false
                        }
                    } label: {
                        Picture(id: picture)
                            .frame(width: width, height: width / aspect)
                            .clipShape(
                                RoundedRectangle(cornerRadius: Corner.md, style: .continuous)
                            )
                            .overlay { if opening { ProgressView().tint(Ink.onPhoto) } }
                    }
                    .buttonStyle(.plain)
                    .disabled(opening)
                    .accessibilityLabel(Strings.quotedPhoto)
                } else {
                    Text(Strings.postUnavailable)
                        .font(.spaceSmall)
                        .foregroundStyle(Ink.dust)
                        .padding(Gap.md)
                        .background(
                            Ink.raised,
                            in: RoundedRectangle(cornerRadius: Corner.md, style: .continuous))
                }
            }

            let bubble = Text(message.text)
                .font(.spaceProse)
                .foregroundStyle(Ink.paper)
                .padding(.horizontal, Gap.lg)
                .padding(.vertical, Gap.sm)
                .background(
                    mine ? Ink.violet.edge : Ink.lifted,
                    in: RoundedRectangle(cornerRadius: Corner.lg, style: .continuous)
                )
                .contentShape(
                    .contextMenuPreview,
                    RoundedRectangle(cornerRadius: Corner.lg, style: .continuous)
                )
                .overlay(alignment: mine ? .bottomLeading : .bottomTrailing) {
                    if let reaction = message.reaction {
                        ChatReactionBadge(reaction: reaction)
                            .offset(x: mine ? -8 : 8, y: 10)
                    }
                }
                .onTapGesture(count: 2) { onDoubleTap?() }
                .accessibilityActions {
                    if let onDoubleTap {
                        Button(
                            message.reaction.map(Strings.removeReaction) ?? Strings.leaveHeart,
                            action: onDoubleTap)
                    }
                    if let onMore {
                        Button(Strings.moreReactions, action: onMore)
                    }
                }
            if let onReact, let onMore {
                bubble.contextMenu {
                    ReactionMenuContent(
                        ownEmoji: message.reaction, onReact: onReact, onMore: onMore)
                }
            } else {
                bubble
            }
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .padding(.bottom, message.reaction == nil ? 0 : Gap.md)
        .padding(mine ? .leading : .trailing, 48)
    }
}
