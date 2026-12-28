import SwiftUI

enum SpaceTab: Hashable {
    case home
    case friends
}

enum SpaceRoute: Hashable {
    case chat(String)
    case widgetStudio
}

struct SpaceToast: Identifiable, Equatable {
    let id = UUID()
    var symbol: String
    var text: String
    var tint = Ink.paper
    var chatFriendID: String?
}

struct PostLift: Identifiable {
    let id = UUID()
    let postID: String
    var from: CGRect?
    var imageIndex = 0
}

@MainActor
@Observable
final class SpaceUI {
    var tab = SpaceTab.home
    var path: [SpaceRoute] = []
    var lift: PostLift?
    var composing = false
    var adding = false
    var showsYou = false
    var leaves = false
    var toast: SpaceToast?
    var droppedPostID: String?

    func openPost(
        _ id: String, in model: SpaceModel, from frame: CGRect? = nil, imageIndex: Int = 0
    ) {
        guard let post = model.post(id), !post.unavailable else {
            Haptics.warning()
            say(
                String(localized: "That post is no longer available"), symbol: "eye.slash.fill",
                tint: Ink.dust)
            return
        }
        model.visit(id)
        let index = min(max(imageIndex, 0), post.images.count - 1)
        lift = PostLift(postID: id, from: frame, imageIndex: index)
    }

    func jumpToPost(_ id: String, in model: SpaceModel, imageIndex: Int = 0) {
        if model.post(id)?.unavailable == false {
            adding = false
            showsYou = false
            path = []
            tab = .home
        }
        openPost(id, in: model, imageIndex: imageIndex)
    }

    func openPost(
        quotedIn quote: SpaceQuote, showing picture: String, by authorID: String,
        from friendID: String, in model: SpaceModel
    ) async {
        do { try await model.fetchPost(quote.postID, by: authorID) } catch {
            model.notice = SpaceRuntime.message(error)
            return
        }
        // By now the person can have left the chat.
        guard path.last == .chat(friendID) else { return }
        let images = model.post(quote.postID)?.images
        jumpToPost(quote.postID, in: model, imageIndex: images?.firstIndex(of: picture) ?? 0)
    }

    // A link waits while someone writes a post, because following it would throw the post away.
    func followLinks(in model: SpaceModel) {
        guard !composing else { return }
        if let link = model.deepLinkPost {
            model.deepLinkPost = nil
            jumpToPost(link.postID, in: model, imageIndex: link.page)
        }
        if model.deepLinkSettings {
            model.deepLinkSettings = false
            adding = false
            lift = nil
            path = []
            openWidgetStudio()
        }
    }

    func openChat(_ friendID: String) {
        if path.last != .chat(friendID) { path.append(.chat(friendID)) }
    }

    func openWidgetStudio() {
        showsYou = false
        if path.last != .widgetStudio { path.append(.widgetStudio) }
    }

    func sayPoked(_ friend: SpacePerson, in model: SpaceModel) {
        say(
            String(localized: "You poked \(model.plainName(friend))"), symbol: "hand.wave.fill",
            tint: Ink.violet, chat: friend.id)
    }

    func say(_ text: String, symbol: String, tint: Color = Ink.paper, chat friendID: String? = nil)
    {
        withAnimation(.lively) {
            toast = SpaceToast(symbol: symbol, text: text, tint: tint, chatFriendID: friendID)
        }
        AccessibilityNotification.Announcement(text).post()
    }
}

struct SpaceShell: View {
    let model: SpaceModel
    let profiles: SpaceRuntime
    @State private var ui: SpaceUI
    @Environment(\.scenePhase) private var scenePhase

    init(model: SpaceModel, profiles: SpaceRuntime, ui: SpaceUI = SpaceUI()) {
        self.model = model
        self.profiles = profiles
        _ui = State(initialValue: ui)
    }

    var body: some View {
        ZStack {
            if model.phase == .ready {
                screens
            } else {
                Ink.canvas.ignoresSafeArea()
                if model.phase == .opening {
                    WaitingScreen(title: "Opening your space")
                } else {
                    UnreachableScreen {
                        Task { try? await model.refresh() }
                    } logOut: {
                        Task { await profiles.logOut() }
                    }
                }
            }
        }
        .animation(.fade, value: model.phase)
        .onChange(of: scenePhase) { old, new in
            if new == .background {
                model.markFeedSeen()
            } else if old == .background {
                Task { try? await model.refresh() }
            }
        }
    }

    private var screens: some View {
        @Bindable var ui = ui
        return NavigationStack(path: $ui.path) {
            ZStack {
                Ink.canvas.ignoresSafeArea()

                HomeScreen(model: model)
                    .opacity(ui.tab == .home ? 1 : 0)
                    .scaleEffect(ui.tab == .home ? 1 : 0.97)
                    .allowsHitTesting(ui.tab == .home)
                    .accessibilityHidden(ui.tab != .home || ui.lift != nil)

                FriendsScreen(model: model)
                    .opacity(ui.tab == .friends ? 1 : 0)
                    .scaleEffect(ui.tab == .friends ? 1 : 0.97)
                    .allowsHitTesting(ui.tab == .friends)
                    .accessibilityHidden(ui.tab != .friends || ui.lift != nil)

                SpaceBar(model: model)
                    .accessibilityHidden(ui.lift != nil)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, Gap.sm)

                if let lift = ui.lift {
                    PostDetail(model: model, lift: lift)
                        .id(lift.id)
                        .zIndex(2)
                }
            }
            .animation(.settle, value: ui.tab)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: SpaceRoute.self) { route in
                switch route {
                case .chat(let friendID): ChatScreen(model: model, friendID: friendID)
                case .widgetStudio: WidgetStudio(model: model)
                }
            }
        }
        .overlay(alignment: .top) { if !ui.adding { ToastLayer() } }
        .environment(ui)
        .transition(.opacity)
        .sheet(isPresented: $ui.composing) {
            ComposeScreen(model: model)
                .environment(ui)
                .preferredColorScheme(.dark)
        }
        .sheet(
            isPresented: $ui.showsYou,
            onDismiss: { if ui.leaves { Task { await profiles.logOut() } } }
        ) {
            YouSheet(model: model, profiles: profiles)
                .environment(ui)
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $ui.adding) {
            AddFriendSheet(model: model)
                .environment(ui)
                .preferredColorScheme(.dark)
        }
        .onChange(of: model.notice, initial: true) { _, notice in
            guard let notice else { return }
            model.notice = nil
            ui.say(notice, symbol: "exclamationmark.circle.fill", tint: Ink.ember)
        }
        .task(id: ui.toast?.id) {
            guard ui.toast != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { withAnimation(.settle) { ui.toast = nil } }
        }
        .onChange(of: model.deepLinkPost, initial: true) { ui.followLinks(in: model) }
        .onChange(of: model.deepLinkSettings, initial: true) { ui.followLinks(in: model) }
        .onChange(of: ui.composing) { ui.followLinks(in: model) }
    }
}

struct ToastLayer: View {
    @Environment(SpaceUI.self) private var ui

    var body: some View {
        ZStack {
            if let toast = ui.toast {
                Button {
                    if let friendID = toast.chatFriendID { ui.openChat(friendID) }
                    withAnimation(.settle) { ui.toast = nil }
                } label: {
                    SpaceToastView(toast: toast)
                }
                .buttonStyle(.press)
                .padding(.top, Gap.sm)
                .padding(.horizontal, SpaceMetrics.margin)
                .transition(.move(edge: .top).combined(with: .opacity))
                .id(toast.id)
            }
        }
    }
}

private struct SpaceBar: View {
    let model: SpaceModel
    @Environment(SpaceUI.self) private var ui
    @Namespace private var pill

    private var waiting: Int { model.unreadIDs.count + model.requests.count }

    var body: some View {
        HStack(spacing: Gap.xs) {
            tab(.home, "Home", "rectangle.stack.fill", badge: 0)

            Button {
                Haptics.tap()
                ui.composing = true
            } label: {
                Image(systemName: "plus")
                    .font(.spaceIcon(.large, weight: .heavy))
                    .foregroundStyle(Ink.canvas)
                    .frame(width: 60, height: 46)
                    .background(Ink.paper, in: Capsule())
            }
            .buttonStyle(.press)
            .accessibilityLabel("New post")

            tab(.friends, "Friends", "person.2.fill", badge: waiting)
        }
        // Any larger and it is wider than a zoomed iPhone.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .padding(Gap.xs)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(Ink.line, lineWidth: 1) }
        .shadow(color: Ink.scrim, radius: 20, y: 10)
    }

    private func tab(
        _ tab: SpaceTab, _ title: LocalizedStringKey, _ symbol: String, badge: Int
    ) -> some View {
        let selected = ui.tab == tab
        return Button {
            guard !selected else { return }
            Haptics.tick()
            ui.tab = tab
        } label: {
            ZStack {
                // Both labels take part in the width, so the two tabs are always as wide.
                label("Home", "rectangle.stack.fill").hidden()
                label("Friends", "person.2.fill").hidden()
                label(title, symbol, badge: badge)
            }
            .foregroundStyle(selected ? Ink.paper : Ink.dust)
            .padding(.horizontal, Gap.md)
            .frame(height: 46)
            .background {
                if selected {
                    Capsule().fill(Ink.glass)
                        .matchedGeometryEffect(id: "pill", in: pill)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.press)
        .accessibilityLabel(badge > 0 ? Text("\(Text(title)), \(badge) new") : Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func label(
        _ title: LocalizedStringKey, _ symbol: String, badge: Int = 0
    ) -> some View {
        HStack(spacing: Gap.sm) {
            Image(systemName: symbol)
                .font(.spaceIcon(.medium))
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Circle().fill(Ink.violet)
                            .frame(width: 9, height: 9)
                            .overlay { Circle().strokeBorder(Ink.canvas, lineWidth: 1.5) }
                            .offset(x: 6, y: -5)
                    }
                }
            Text(title).font(.spaceLabel).fixedSize()
        }
    }
}

private struct YouSheet: View {
    let model: SpaceModel
    let profiles: SpaceRuntime
    @State private var editing = false
    @State private var leaving = false
    @Environment(SpaceUI.self) private var ui

    var body: some View {
        let mine = model.ownPosts
        ScrollView {
            VStack(alignment: .leading, spacing: Gap.xl) {
                HStack(spacing: Gap.lg) {
                    Face(person: model.me, size: 64)
                    VStack(alignment: .leading, spacing: Gap.hair) {
                        Text(model.me.name).font(.spaceTitle).foregroundStyle(Ink.paper)
                        Text(verbatim: "@\(model.me.username)").font(.spaceLabel)
                            .foregroundStyle(Ink.dust)
                    }
                    Spacer(minLength: 0)
                    Button {
                        Haptics.tap()
                        editing = true
                    } label: {
                        Text("Edit")
                            .font(.spaceLabel)
                            .foregroundStyle(Ink.paper)
                            .padding(.horizontal, Gap.lg)
                            .frame(height: 44)
                            .background(Ink.lifted, in: Capsule())
                    }
                    .buttonStyle(.press)
                    .disabled(!profiles.hasProfile)
                    .opacity(profiles.hasProfile ? 1 : 0.4)
                    .accessibilityLabel("Edit profile")
                }

                if !mine.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: Gap.md) {
                            ForEach(mine) { post in
                                Button {
                                    ui.showsYou = false
                                    ui.openPost(post.id, in: model)
                                } label: {
                                    Picture(id: post.images[0])
                                        .frame(width: 104, height: 104)
                                        .clipShape(
                                            RoundedRectangle(
                                                cornerRadius: Corner.md, style: .continuous))
                                }
                                .buttonStyle(.press)
                                .accessibilityLabel("Your post from \(post.spokenAge)")
                                .task(id: model.hasMoreOwnPosts) {
                                    if mine.suffix(6).contains(where: { $0.id == post.id }) {
                                        await model.loadMoreOwnPosts()
                                    }
                                }
                            }
                        }
                    }
                }

                Button {
                    Haptics.tap()
                    ui.openWidgetStudio()
                } label: {
                    HStack(spacing: Gap.md) {
                        Image(systemName: "square.grid.2x2.fill")
                            .font(.spaceIcon(.medium))
                            .foregroundStyle(Ink.leaf)
                        VStack(alignment: .leading, spacing: Gap.hair) {
                            Text("Friends on your Home Screen").font(.spaceName)
                            Text("Choose whose photos appear there").font(.spaceSmall)
                                .foregroundStyle(Ink.dust)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.spaceIcon(.small, weight: .bold))
                            .foregroundStyle(Ink.dust)
                    }
                    .foregroundStyle(Ink.paper)
                    .padding(Gap.lg)
                    .background(
                        Ink.lifted,
                        in: RoundedRectangle(cornerRadius: Corner.lg, style: .continuous))
                }
                .buttonStyle(.press)

                Button {
                    leaving = true
                } label: {
                    Text("Log out")
                        .font(.spaceName)
                        .foregroundStyle(Ink.dust)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.press)
            }
        }
        .sheet(isPresented: $editing) {
            ProfileScreen(model: model, profiles: profiles)
                .preferredColorScheme(.dark)
        }
        .task { await profiles.refresh() }
        .task { await model.loadOwnPosts() }
        .logOutDialog(isPresented: $leaving) {
            ui.leaves = true
            ui.showsYou = false
        }
        .padding(SpaceMetrics.margin)
        .padding(.top, Gap.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Ink.raised.ignoresSafeArea())
        .presentationDetents([.fraction(0.64), .large])
        .presentationDragIndicator(.visible)
    }
}
