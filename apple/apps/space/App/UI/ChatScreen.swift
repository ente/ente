import SwiftUI

struct ChatScreen: View {
    let model: SpaceModel
    let friendID: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft = ""
    @State private var leaving = false
    @State private var atTop = false
    @State private var topEdge = TopEdge()
    @FocusState private var focused: Bool
    @Environment(SpaceUI.self) private var ui
    @Environment(\.scenePhase) private var scenePhase

    private var isActive: Bool { scenePhase == .active }

    var body: some View {
        Group {
            if let friend = model.friend(friendID) {
                thread(friend)
            } else {
                gone
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Ink.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    }

    private func thread(_ friend: SpacePerson) -> some View {
        let messages = model.messages(friendID)
        let received = messages.filter { !$0.mine || $0.loved }.count
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    if model.hasEarlier(friendID) {
                        ProgressView().tint(Ink.dust)
                            .frame(minHeight: 44)
                            .onGeometryChange(for: CGFloat.self) {
                                $0.frame(in: .scrollView).maxY
                                    / ($0.bounds(of: .scrollView)?.height ?? 1)
                            } action: {
                                topEdge.fraction = $0
                                atTop = $0 > 0
                            }
                            .task(id: atTop ? messages.first?.id : nil) {
                                if atTop { await model.loadEarlier(friendID) }
                            }
                    } else {
                        ChatIntro(friend: friend, model: model)
                    }
                    if model.messagesFailed(friendID) {
                        LoadFailure(text: "Couldn't load messages.") {
                            await model.loadMessages(friendID)
                        }
                        .padding(.top, Gap.lg)
                    } else if model.isLoadingMessages(friendID) {
                        ProgressView().tint(Ink.dust).padding(.top, Gap.xl)
                    }
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        let mine = message.mine
                        let follows = index > 0 && messages[index - 1].mine == mine
                        ChatBubble(
                            message: message, friendID: friendID,
                            friendName: model.spokenName(friend),
                            model: model,
                            love: mine ? nil : { love(message.id) }
                        )
                        .padding(.top, follows ? Gap.xs : Gap.lg)
                        .background(alignment: .top) {
                            Color.clear.frame(height: 0).id(message.id)
                        }
                        .transition(
                            AnyTransition.asymmetric(
                                insertion: .scale(
                                    scale: 0.6, anchor: mine ? .bottomTrailing : .bottomLeading
                                ).combined(with: .opacity),
                                removal: .opacity))
                    }
                }
                .padding(.horizontal, Gap.md)
                .padding(.bottom, Gap.lg)
                .id("thread")
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: received) { if isActive { model.markRead(friendID) } }
            .onChange(of: messages.first?.id) { before, _ in
                guard let before else { return }
                // Older messages push the ones on screen down, so put them back where they were.
                proxy.scrollTo(before, anchor: UnitPoint(x: 0.5, y: topEdge.fraction))
            }
            .onChange(of: messages.last?.id) { before, _ in
                guard before != nil else { return }
                withAnimation(reduceMotion ? .settle : .lively) {
                    proxy.scrollTo("thread", anchor: .bottom)
                }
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
                Button(action: poke) {
                    Image(systemName: "hand.wave.fill")
                        .foregroundStyle(Ink.violet)
                }
                .accessibilityLabel("Poke \(model.spokenName(friend))")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(
                        "Remove friend", systemImage: "person.badge.minus", role: .destructive
                    ) {
                        leaving = true
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
                .confirmationDialog(
                    "Remove \(model.plainName(friend))?", isPresented: $leaving,
                    titleVisibility: .visible
                ) {
                    Button("Remove", role: .destructive, action: remove)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("You'll stop seeing each other's photos and this chat.")
                }
            }
        }
        .task(id: isActive) {
            guard isActive else { return }
            model.markRead(friendID)
            await model.followMessages(friendID)
        }
        .keeping(.message(friendID: friendID), in: model, $draft)
    }

    private func composer(_ friend: SpacePerson) -> some View {
        VStack(alignment: .leading, spacing: Gap.sm) {
            AudienceTag(
                audience: .onlyYou,
                text: "Only you and \(model.plainName(friend)) can read this"
            )
            .padding(.leading, Gap.sm)
            AudienceField(
                text: $draft, audience: .onlyYou, prompt: "Message \(friend.name)",
                focus: $focused, send: send)
        }
        .padding(.horizontal, Gap.md)
        .padding(.top, Gap.sm)
        .padding(.bottom, Gap.sm)
        .background(.ultraThinMaterial)
    }

    private var gone: some View {
        VStack(spacing: Gap.md) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.spaceIcon(.hero, weight: .regular))
                .foregroundStyle(Ink.faint)
            Text("This conversation is no longer here.")
                .font(.spaceWhisper)
                .foregroundStyle(Ink.dust)
        }
        .accessibilityElement(children: .combine)
    }

    private func send() {
        Haptics.tap()
        let text = draft
        draft = ""
        withAnimation(reduceMotion ? .settle : .lively) {
            _ = model.send(friendID, text, nil)
        }
    }

    private func poke() {
        Haptics.knock()
        withAnimation(reduceMotion ? .settle : .pop) {
            _ = model.poke(friendID)
        }
        if let friend = model.friend(friendID) { ui.sayPoked(friend, in: model) }
    }

    private func remove() {
        Haptics.thud()
        ui.path = []
        ui.tab = .friends
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            withAnimation(.settle) { _ = model.unfriend(friendID) }
        }
    }

    private func love(_ id: String) {
        Haptics.tap()
        withAnimation(.pop) {
            _ = model.toggleHeart(id, from: friendID)
        }
    }
}

// Changes on every frame of a scroll, so it must not be observed.
private final class TopEdge {
    var fraction: CGFloat = 0
}

private struct ChatIntro: View {
    let friend: SpacePerson
    let model: SpaceModel

    var body: some View {
        VStack(spacing: Gap.sm) {
            Face(person: friend, size: 84)
            PersonName(person: friend, model: model, font: .spaceTitle)
            if !model.isNamesake(friend) {
                Text(verbatim: "@\(friend.username)")
                    .font(.spaceProse)
                    .foregroundStyle(Ink.dust)
            }
            Squiggle()
                .stroke(Ink.faint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .frame(width: 64, height: 8)
                .padding(.top, Gap.sm)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Gap.xl)
        .padding(.bottom, Gap.sm)
    }
}

private struct ChatBubble: View {
    private static let farSide: CGFloat = 48

    let message: SpaceMessage
    let friendID: String
    let friendName: String
    let model: SpaceModel
    let love: (() -> Void)?
    @Environment(SpaceUI.self) private var ui
    @State private var opening = false

    private var mine: Bool { message.mine }

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            cornerRadii: RectangleCornerRadii(
                topLeading: Corner.lg, bottomLeading: mine ? Corner.lg : Corner.xs,
                bottomTrailing: mine ? Corner.xs : Corner.lg, topTrailing: Corner.lg),
            style: .continuous)
    }

    var body: some View {
        VStack(alignment: mine ? .trailing : .leading, spacing: 0) {
            if let quote = message.quote {
                Group {
                    if let picture = model.quotedPicture(quote),
                        !model.pictures.gone.contains(picture)
                    {
                        print(picture, of: quote)
                    } else {
                        gone
                    }
                }
                .zIndex(1)
                .padding(.bottom, -Gap.md)
            }
            words
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .padding(mine ? .leading : .trailing, Self.farSide)
    }

    private var words: some View {
        Text(message.text)
            .font(.spaceProse)
            .foregroundStyle(Ink.paper)
            .padding(.horizontal, Gap.lg)
            .padding(.top, message.quote == nil ? Gap.sm : Gap.xl)
            .padding(.bottom, Gap.sm)
            .background(mine ? Ink.violet.edge : Ink.lifted, in: shape)
            .overlay(alignment: mine ? .bottomLeading : .bottomTrailing) {
                if message.loved {
                    Image(systemName: "heart.fill")
                        .font(.spaceIcon(.small, weight: .bold))
                        .foregroundStyle(Ink.ember)
                        .padding(Gap.xs)
                        .background(Ink.raised, in: Circle())
                        .overlay { Circle().strokeBorder(Ink.canvas, lineWidth: 1.5) }
                        .offset(x: mine ? -10 : 10, y: 10)
                        .transition(AnyTransition.scale.combined(with: .opacity))
                }
            }
            .contentShape(shape)
            .onTapGesture(count: 2) { love?() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityActions {
                if let love {
                    Button(message.loved ? "Remove heart" : "Leave a heart", action: love)
                }
            }
    }

    private var spoken: String {
        let who = mine ? String(localized: "You") : friendName
        let text = message.text
        switch (message.quote != nil, message.loved) {
        case (false, false): return String(localized: "\(who): \(text)")
        case (false, true): return String(localized: "\(who): \(text), hearted")
        case (true, false): return String(localized: "\(who), about a photo: \(text)")
        case (true, true): return String(localized: "\(who), about a photo: \(text), hearted")
        }
    }

    private func print(_ picture: String, of quote: SpaceQuote) -> some View {
        Button {
            Task { await open(picture, of: quote) }
        } label: {
            face(picture)
                .overlay { if opening { ProgressView().tint(Ink.onPhoto) } }
        }
        .buttonStyle(.press)
        .disabled(opening)
        .accessibilityLabel("Quoted photo")
        .accessibilityHint("Opens the post")
    }

    private func open(_ picture: String, of quote: SpaceQuote) async {
        opening = true
        // A private reply always goes to the author of the photo it quotes.
        await ui.openPost(
            quotedIn: quote, showing: picture, by: mine ? friendID : model.me.id, from: friendID,
            in: model)
        opening = false
    }

    private func face(_ picture: String) -> some View {
        let aspect = model.pictures.printAspect(picture)
        let width: CGFloat = aspect > 1 ? 196 : 150
        return Picture(id: picture)
            .frame(width: width, height: width / aspect)
            .clipShape(RoundedRectangle(cornerRadius: Corner.md, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Corner.md, style: .continuous)
                    .strokeBorder(Ink.glass, lineWidth: 1)
            }
            .rotationEffect(.degrees(tilt))
            .shadow(color: Ink.scrim, radius: 10, y: 6)
    }

    private var tilt: Double { mine ? 2.5 : -2.5 }

    private var gone: some View {
        VStack(spacing: Gap.sm) {
            Image(systemName: "eye.slash").font(.spaceIcon(.large)).foregroundStyle(Ink.faint)
            Text("This post is unavailable").font(.spaceSmall).foregroundStyle(Ink.dust)
        }
        .padding(Gap.lg)
        .padding(.bottom, Gap.sm)
        .background(
            Ink.canvas, in: RoundedRectangle(cornerRadius: Corner.md, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: Corner.md, style: .continuous)
                .strokeBorder(Ink.faint, style: StrokeStyle(lineWidth: 1.2, dash: [6, 6]))
        }
        .rotationEffect(.degrees(tilt))
        .accessibilityElement(children: .combine)
    }
}
