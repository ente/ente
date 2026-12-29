import EnteAccountsFlow
import EnteComponents
import SwiftUI

enum SpaceTab: Hashable { case home, friends }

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

struct AccountRoot: View {
    let model: SpaceModel
    let runtime: SpaceRuntime

    var body: some View {
        EnteTheme(app: .space) {
            ZStack {
                Ink.canvas.ignoresSafeArea()
                page
            }
            .animation(.settle, value: runtime.stage)
        }
        .task { await runtime.open() }
    }

    @ViewBuilder private var page: some View {
        switch runtime.stage {
        case .starting: EmptyView()
        case .welcome:
            WelcomeScreen(
                onCreate: {
                    Haptics.tap()
                    Task { await runtime.createAccount() }
                },
                onSignIn: {
                    Haptics.tap()
                    Task { await runtime.signIn() }
                })
        case .unfinishedSignup(let pending):
            UnfinishedSignupPage(
                pending: pending,
                onResume: { runtime.resumeSignup(pending) },
                onDiscard: { Task { await runtime.discardSignup(pending) } },
                onClose: runtime.closePage)
        case .authenticating(let form):
            AuthenticationPage(
                authentication: form,
                onBack: { runtime.changeEmail(form) },
                onClose: runtime.closePage
            )
            .id(ObjectIdentifier(form))
        case .recoveryKey(let login):
            NewRecoveryKeyPage(
                neutral: true,
                loadWords: { try await runtime.recoveryWords(login) },
                errorMessage: SpaceRuntime.message,
                onConfirmed: { Task { await runtime.confirmRecoveryKey(login) } })
        case .settingUp:
            WaitingScreen(title: "Setting things up")
        case .profileSetup:
            ProfileScreen(model: model, runtime: runtime, isSetup: true)
        case .home:
            SpaceShell(model: model, runtime: runtime)
        case .leaving:
            WaitingScreen(title: "Logging out")
        case .signInAgain(let login):
            NoticePage(
                title: "Sign in again",
                note: Text(
                    "Your sign-in ended. Sign in as \(login.email) to pick up where you left off."),
                actionTitle: String(localized: "Sign in again"),
                action: runtime.signInAgain,
                endsSessions: false,
                logOut: { Task { await runtime.logOut() } })
        case .failed(let failure):
            NoticePage(
                title: "That didn't work",
                note: Text(failure.message),
                actionTitle: String(localized: "Try again"),
                action: { Task { await failure.retry() } },
                logOut: runtime.hasSavedLogin ? { Task { await runtime.logOut() } } : nil)
        }
    }
}

@MainActor
@Observable
final class SpaceUI {
    var tab = SpaceTab.home
    var path: [SpaceRoute] = []
    var openedPost: SpaceModel.PostLink?
    var composing = false
    var adding = false
    var showsYou = false
    var leaves = false
    var toast: SpaceToast?
    var droppedPostID: Int64?

    func openPost(_ id: Int64, in model: SpaceModel, imageIndex: Int = 0) {
        guard let post = model.post(id), post.isShowable else {
            Haptics.warning()
            say(
                String(localized: "That post is no longer available"), symbol: "eye.slash.fill",
                tint: Ink.dust)
            return
        }
        model.visit(id)
        openedPost = SpaceModel.PostLink(
            postID: id, page: min(max(imageIndex, 0), post.photos.count - 1))
    }

    func jumpToPost(_ id: Int64, in model: SpaceModel, imageIndex: Int = 0) {
        if model.post(id)?.isShowable == true {
            adding = false
            showsYou = false
            path = []
            tab = .home
        }
        openPost(id, in: model, imageIndex: imageIndex)
    }

    func openPost(
        quotedIn quote: Quote, showing picture: String, by authorID: String,
        from friendID: String, in model: SpaceModel
    ) async {
        do { try await model.fetchPost(quote.post, by: authorID) } catch {
            model.notice = SpaceRuntime.message(error)
            return
        }
        guard path.last == .chat(friendID) else { return }
        let index = model.post(quote.post)?.photos.firstIndex { $0.picture == picture } ?? 0
        jumpToPost(quote.post, in: model, imageIndex: index)
    }

    func followLinks(in model: SpaceModel) {
        guard !composing else { return }
        if let link = model.deepLinkPost {
            model.deepLinkPost = nil
            jumpToPost(link.postID, in: model, imageIndex: link.page)
        }
        if model.deepLinkSettings {
            model.deepLinkSettings = false
            adding = false
            openedPost = nil
            path = []
            openWidgetStudio()
        }
    }

    func openChat(_ friendID: String) {
        openedPost = nil
        if path.last != .chat(friendID) { path.append(.chat(friendID)) }
    }

    func openWidgetStudio() {
        showsYou = false
        if path.last != .widgetStudio { path.append(.widgetStudio) }
    }

    func sayPoked(_ friend: Person, in model: SpaceModel) {
        say(
            String(localized: "You poked \(model.plainName(friend))"),
            symbol: "hand.wave.fill", tint: Ink.violet, chat: friend.id)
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
    let runtime: SpaceRuntime
    @State private var ui = SpaceUI()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            if model.phase == .ready {
                screens
            } else {
                Ink.canvas.ignoresSafeArea()
                if model.phase == .opening {
                    WaitingScreen(title: "Opening your space")
                } else {
                    NoticePage(
                        title: "Couldn't reach your space.",
                        actionTitle: String(localized: "Try again"),
                        action: { Task { try? await model.refresh() } },
                        logOut: { Task { await runtime.logOut() } })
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
            ZStack(alignment: .bottom) {
                Ink.canvas.ignoresSafeArea()
                Group {
                    if ui.tab == .home {
                        HomeScreen(model: model)
                    } else {
                        FriendsScreen(model: model)
                    }
                }
                SpaceBar(model: model)
                    .padding(.bottom, Gap.sm)
            }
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
        .fullScreenCover(item: $ui.openedPost) { link in
            PostDetail(model: model, link: link)
                .environment(ui)
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $ui.composing) {
            ComposeScreen(model: model)
                .environment(ui)
                .preferredColorScheme(.dark)
        }
        .sheet(
            isPresented: $ui.showsYou,
            onDismiss: { if ui.leaves { Task { await runtime.logOut() } } }
        ) {
            YouSheet(model: model, runtime: runtime)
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
        if let toast = ui.toast {
            Button {
                if let friendID = toast.chatFriendID { ui.openChat(friendID) }
                withAnimation(.settle) { ui.toast = nil }
            } label: {
                HStack(spacing: Gap.sm) {
                    Image(systemName: toast.symbol)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(toast.tint)
                    Text(toast.text).font(.spaceLabel).foregroundStyle(Ink.paper).lineLimit(2)
                    if toast.chatFriendID != nil {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Ink.dust)
                    }
                }
                .padding(.horizontal, Gap.lg).padding(.vertical, Gap.md)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(toast.tint.edge, lineWidth: 1) }
                .shadow(color: Ink.scrim, radius: 16, y: 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(toast.text)
            }
            .buttonStyle(.plain)
            .padding(.top, Gap.sm)
            .padding(.horizontal, SpaceMetrics.margin)
            .transition(.move(edge: .top).combined(with: .opacity))
            .id(toast.id)
        }
    }
}

private struct SpaceBar: View {
    let model: SpaceModel
    @Environment(SpaceUI.self) private var ui

    var body: some View {
        @Bindable var ui = ui
        HStack(spacing: Gap.xs) {
            SegmentedPill(
                selection: $ui.tab,
                options: [
                    .init(
                        value: .home, title: "Home", symbol: "rectangle.stack.fill",
                        tint: Ink.glass, onTint: Ink.paper),
                    .init(
                        value: .friends, title: "Friends", symbol: "person.2.fill",
                        tint: Ink.glass, onTint: Ink.paper,
                        badge: model.unreadCount + model.requests.count),
                ],
                expand: false,
                container: .clear)

            Button {
                Haptics.tap()
                ui.composing = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .heavy))
                    .foregroundStyle(Ink.canvas)
                    .frame(width: 56, height: 44)
                    .background(Ink.paper, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New post")
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .padding(Gap.xs)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(Ink.line, lineWidth: 1) }
        .shadow(color: Ink.scrim, radius: 20, y: 10)
    }
}

private struct YouSheet: View {
    let model: SpaceModel
    let runtime: SpaceRuntime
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
                        Text(model.me.displayName).font(.spaceTitle).foregroundStyle(Ink.paper)
                        Text(verbatim: "@\(model.me.username)").font(.spaceLabel).foregroundStyle(
                            Ink.dust)
                    }
                    Spacer(minLength: 0)
                    ActionButton(
                        String(localized: "Edit"), variant: .secondary, size: .small,
                        density: .compact
                    ) {
                        Haptics.tap()
                        editing = true
                    }
                    .disabled(!runtime.hasProfile)
                }

                if !mine.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: Gap.md) {
                            ForEach(mine) { post in
                                Button {
                                    ui.showsYou = false
                                    ui.openPost(post.id, in: model)
                                } label: {
                                    Picture(id: post.photos[0].picture)
                                        .frame(width: 104, height: 104)
                                        .clipShape(
                                            RoundedRectangle(
                                                cornerRadius: Corner.md, style: .continuous))
                                }
                                .buttonStyle(.plain)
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
                        Image(systemName: "square.grid.2x2.fill").foregroundStyle(Ink.leaf)
                        VStack(alignment: .leading, spacing: Gap.hair) {
                            Text("Friends on your Home Screen").font(.spaceName)
                            Text("Choose whose photos appear there").font(.spaceSmall)
                                .foregroundStyle(Ink.dust)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(
                            Ink.dust)
                    }
                    .foregroundStyle(Ink.paper)
                    .padding(Gap.lg)
                    .background(
                        Ink.lifted,
                        in: RoundedRectangle(cornerRadius: Corner.lg, style: .continuous))
                }
                .buttonStyle(.plain)

                ActionButton(
                    String(localized: "Log out"), variant: .link, size: .small, density: .compact
                ) { leaving = true }
                .frame(maxWidth: .infinity)
            }
        }
        .sheet(isPresented: $editing) {
            ProfileScreen(model: model, runtime: runtime, isSetup: false)
                .preferredColorScheme(.dark)
        }
        .task { await runtime.refresh() }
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
