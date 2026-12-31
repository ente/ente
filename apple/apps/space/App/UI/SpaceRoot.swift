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
    var openComposer = false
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
            WaitingScreen(title: Strings.settingThingsUp)
        case .profileSetup:
            ProfileScreen(model: model, runtime: runtime, isSetup: true)
        case .home:
            SpaceShell(model: model, runtime: runtime)
        case .leaving:
            WaitingScreen(title: Strings.loggingOut)
        case .signInAgain(let login):
            NoticePage(
                title: Strings.signInAgain,
                note: Text(Strings.signInAgainNote(login.email)),
                actionTitle: Strings.signInAgain,
                action: runtime.signInAgain,
                endsSessions: false,
                logOut: { Task { await runtime.logOut() } })
        case .failed(let failure):
            NoticePage(
                title: Strings.thatDidntWork,
                note: Text(failure.message),
                actionTitle: Strings.tryAgain,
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
            say(Strings.postNoLongerAvailable, symbol: "eye.slash.fill", tint: Ink.dust)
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
            Strings.youPoked(model.plainName(friend)),
            symbol: "hand.wave.fill", tint: Ink.violet, chat: friend.id)
    }

    func say(
        _ text: String, symbol: String, tint: Color = Ink.paper, chat friendID: String? = nil,
        openComposer: Bool = false
    ) {
        withAnimation(.lively) {
            toast = SpaceToast(
                symbol: symbol, text: text, tint: tint, chatFriendID: friendID,
                openComposer: openComposer)
        }
        AccessibilityNotification.Announcement(text).post()
    }

    func handlePushTap(_ tap: SpacePushTap, in model: SpaceModel) async {
        switch tap {
        case .post(let authorID, let postID):
            switch await model.verifyPost(postID, by: authorID) {
            case .found(let post):
                jumpToPost(post.id, in: model)
            case .unavailable:
                Haptics.warning()
                say(Strings.postNoLongerAvailable, symbol: "eye.slash.fill", tint: Ink.dust)
            case .offline:
                say(Strings.pushPostOffline, symbol: "wifi.slash", tint: Ink.ember)
            }
        case .chat(let friendID):
            if model.friend(friendID) == nil { await model.refreshPeopleNow() }
            if model.friend(friendID) != nil {
                adding = false
                showsYou = false
                openChat(friendID)
            } else {
                adding = false
                showsYou = false
                openedPost = nil
                path = []
                tab = .friends
                say(Strings.conversationGone, symbol: "person.slash", tint: Ink.dust)
            }
        case .poke(_, let actorName):
            adding = false
            showsYou = false
            openedPost = nil
            path = []
            tab = .home
            say(
                Strings.pushPokePrompt(actorName), symbol: "hand.wave.fill", tint: Ink.violet,
                openComposer: true)
        case .friends:
            adding = false
            showsYou = false
            openedPost = nil
            path = []
            tab = .friends
            await model.refreshPeopleNow()
        case .home:
            adding = false
            showsYou = false
            openedPost = nil
            path = []
            tab = .home
            try? await model.refresh()
        }
    }
}

struct SpaceShell: View {
    let model: SpaceModel
    let runtime: SpaceRuntime
    @State private var ui = SpaceUI()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if model.phase == .ready {
                screens
            } else {
                Ink.canvas.ignoresSafeArea()
                if model.phase == .opening {
                    WaitingScreen(title: Strings.openingYourSpace)
                } else {
                    NoticePage(
                        title: Strings.couldntReachSpace,
                        actionTitle: Strings.tryAgain,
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
            ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    Ink.canvas.ignoresSafeArea()
                    if ui.tab == .home {
                        HomeScreen(model: model)
                    } else {
                        FriendsScreen(model: model)
                    }
                    SpaceBar(model: model) {
                        withAnimation(reduceMotion ? nil : .settle) {
                            proxy.scrollTo(ui.tab, anchor: .top)
                        }
                    }
                    .padding(.bottom, Gap.sm)
                }
            }
            .overlay(alignment: .top) { if !ui.adding && ui.openedPost == nil { ToastLayer() } }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: SpaceRoute.self) { route in
                Group {
                    switch route {
                    case .chat(let friendID): ChatScreen(model: model, friendID: friendID)
                    case .widgetStudio: WidgetStudio(model: model)
                    }
                }
                .overlay(alignment: .top) { if !ui.adding && ui.openedPost == nil { ToastLayer() } }
            }
        }
        .environment(ui)
        .sheet(item: $ui.openedPost) { link in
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
        .onChange(of: ui.composing) {
            ui.followLinks(in: model)
            if !ui.composing, let tap = model.pendingPush {
                model.pendingPush = nil
                Task { await ui.handlePushTap(tap, in: model) }
            }
        }
        .onChange(of: model.pendingPush, initial: true) { _, tap in
            guard let tap, !ui.composing else { return }
            model.pendingPush = nil
            Task { await ui.handlePushTap(tap, in: model) }
        }
        .onChange(of: ui.path, initial: true) { updateActivePushScreen() }
        .onChange(of: ui.openedPost, initial: true) { updateActivePushScreen() }
        .onChange(of: ui.tab, initial: true) {
            if ui.tab == .friends {
                runtime.push.clearDelivered(threadIDs: ["friends"])
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                updateActivePushScreen()
                if ui.tab == .friends {
                    runtime.push.clearDelivered(threadIDs: ["friends"])
                }
            }
        }
    }

    private func updateActivePushScreen() {
        let chatID: String? =
            if case .chat(let friendID) = ui.path.last { friendID } else { nil }
        let postID = ui.openedPost?.postID
        runtime.push.setActiveScreen(chatFriendID: chatID, postID: postID)
        var cleared: Set<String> = []
        if let chatID {
            cleared.insert("chat:\(chatID)")
            cleared.insert("poke:\(chatID)")
        }
        if let postID { cleared.insert("post:\(postID)") }
        runtime.push.clearDelivered(threadIDs: cleared)
    }
}

struct ToastLayer: View {
    @Environment(SpaceUI.self) private var ui

    var body: some View {
        if let toast = ui.toast {
            Button {
                if toast.openComposer && !ui.composing {
                    ui.composing = true
                } else if let friendID = toast.chatFriendID {
                    ui.openChat(friendID)
                }
                withAnimation(.settle) { ui.toast = nil }
            } label: {
                HStack(spacing: Gap.sm) {
                    Image(systemName: toast.symbol)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(toast.tint)
                    Text(toast.text).font(.spaceLabel).foregroundStyle(Ink.paper).lineLimit(2)
                    if toast.chatFriendID != nil || toast.openComposer {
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
    let onReselect: () -> Void
    @Environment(SpaceUI.self) private var ui

    var body: some View {
        HStack(spacing: Gap.xs) {
            SegmentedPill(
                selection: Binding(
                    get: { ui.tab },
                    set: { tab in
                        ui.tab = tab
                        if tab == .friends {
                            Task { await model.refreshPeopleNow() }
                        }
                    }),
                options: [
                    .init(
                        value: .home, title: Strings.home, symbol: "rectangle.stack.fill",
                        tint: Ink.glass, onTint: Ink.paper),
                    .init(
                        value: .friends, title: Strings.friends, symbol: "person.2.fill",
                        tint: Ink.glass, onTint: Ink.paper,
                        badge: model.unreadCount + model.requests.count),
                ],
                expand: false,
                container: .clear,
                onReselect: onReselect)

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
            .accessibilityLabel(Strings.newPost)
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
    @Environment(\.scenePhase) private var scenePhase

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
                        Strings.edit, variant: .secondary, size: .small,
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
                                .accessibilityLabel(Strings.yourPostFrom(post.spokenAge))
                                .task(id: model.hasMoreOwnPosts) {
                                    if mine.suffix(6).contains(where: { $0.id == post.id }) {
                                        await model.loadMoreOwnPosts()
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, -SpaceMetrics.margin)
                    .contentMargins(.horizontal, SpaceMetrics.margin, for: .scrollContent)
                }

                VStack(spacing: Gap.sm) {
                    Button {
                        Haptics.tap()
                        ui.openWidgetStudio()
                    } label: {
                        HStack(spacing: Gap.md) {
                            Image(systemName: "square.grid.2x2.fill")
                                .foregroundStyle(Ink.leaf)
                                .frame(width: 24)
                            Text(Strings.friendsOnHomeScreen).font(.spaceName)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption.bold())
                                .foregroundStyle(Ink.dust)
                        }
                        .foregroundStyle(Ink.paper)
                        .padding(.horizontal, Gap.lg)
                        .padding(.vertical, Gap.md)
                        .frame(minHeight: 56)
                        .background(
                            Ink.lifted,
                            in: RoundedRectangle(cornerRadius: Corner.lg, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    NotificationToggleRow(push: runtime.push)
                }

                ActionButton(
                    Strings.logOut, variant: .link, size: .small, density: .compact
                ) { leaving = true }
                .frame(maxWidth: .infinity)
            }
            .padding(SpaceMetrics.margin)
            .padding(.top, Gap.lg)
        }
        .sheet(isPresented: $editing) {
            ProfileScreen(model: model, runtime: runtime, isSetup: false)
                .preferredColorScheme(.dark)
        }
        .task { await runtime.refresh() }
        .task { await model.loadOwnPosts() }
        .task { await runtime.push.refreshPermissionStatus() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await runtime.push.refreshPermissionStatus() } }
        }
        .logOutDialog(isPresented: $leaving) {
            ui.leaves = true
            ui.showsYou = false
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Ink.raised.ignoresSafeArea())
        .presentationDetents([.fraction(0.64), .large])
        .presentationDragIndicator(.visible)
    }
}

private struct NotificationToggleRow: View {
    let push: SpacePushController

    var body: some View {
        Toggle(
            isOn: Binding(
                get: { push.isEnabled },
                set: { enabled in Task { await push.toggle(enabled: enabled) } })
        ) {
            HStack(spacing: Gap.md) {
                Image(systemName: "bell.fill")
                    .foregroundStyle(push.isEnabled ? Ink.leaf : Ink.dust)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: Gap.hair) {
                    Text(Strings.notifications).font(.spaceName).foregroundStyle(Ink.paper)
                    if push.needsSettings {
                        Text(Strings.turnOnInSettings)
                            .font(.spaceSmall)
                            .foregroundStyle(Ink.dust)
                    }
                }
            }
        }
        .tint(Ink.leaf)
        .disabled(push.busy)
        .padding(.horizontal, Gap.lg)
        .padding(.vertical, Gap.md)
        .frame(minHeight: 56)
        .background(
            Ink.lifted,
            in: RoundedRectangle(cornerRadius: Corner.lg, style: .continuous))
    }
}
