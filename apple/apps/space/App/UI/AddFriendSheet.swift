import EnteComponents
import SwiftUI

struct AddFriendSheet: View {
    let model: SpaceModel
    @Environment(SpaceUI.self) private var ui

    @State private var username = ""
    @State private var problem: String?
    @State private var sending = false

    private var ready: Bool { !username.isEmpty && !sending }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Gap.xl) {
                VStack(alignment: .leading, spacing: Gap.xs) {
                    Text(Strings.addAFriend).font(.spaceTitle).foregroundStyle(Ink.paper)
                        .accessibilityAddTraits(.isHeader)
                    Text(Strings.askForUsername).font(.spaceLabel).foregroundStyle(
                        Ink.dust)
                }

                InputField(
                    text: $username,
                    placeholder: Strings.usernamePlaceholder,
                    message: problem,
                    state: problem == nil ? .normal : .error,
                    leading: { Text(verbatim: "@") }
                )
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.send)
                .onSubmit(send)
                .disabled(sending)

                ActionButton(Strings.sendRequest, loading: sending, action: send)
                    .disabled(!ready)

                HStack(spacing: Gap.md) {
                    Text(Strings.friendsCanAddYouAs(model.me.username))
                        .font(.spaceLabel).foregroundStyle(Ink.dust)
                    Spacer(minLength: 0)
                    ActionButton(
                        Strings.copy, variant: .secondary, size: .small,
                        density: .compact
                    ) {
                        Haptics.tap()
                        UIPasteboard.general.string = model.me.username
                        ui.say(Strings.usernameCopied, symbol: "doc.on.doc.fill")
                    }
                }
            }
            .padding(SpaceMetrics.margin)
            .padding(.top, Gap.lg)
        }
        .scrollBounceBehavior(.basedOnSize)
        .overlay(alignment: .top) { ToastLayer() }
        .background(Ink.raised.ignoresSafeArea())
        .presentationBackground(Ink.raised)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(sending)
        .onChange(of: username) { _, typed in
            let clean = sanitizeUsername(typed: typed)
            if clean != typed { username = clean }
            problem = nil
        }
    }

    private func send() {
        guard ready else { return }
        guard username != model.me.username else { return refuse(Strings.thatsYou) }
        Haptics.tap()
        sending = true
        Task { [username] in
            defer { sending = false }
            do {
                let state = try await model.addFriend(username)
                Haptics.success()
                ui.adding = false
                try? await Task.sleep(for: .milliseconds(400))
                switch state {
                case .requested:
                    ui.say(
                        Strings.requestSentTo(username),
                        symbol: "paperplane.fill", tint: Ink.leaf)
                case .friends:
                    ui.say(
                        Strings.youAndUsernameAreFriends(username),
                        symbol: "person.2.fill", tint: Ink.leaf)
                }
            } catch {
                refuse(Self.message(error, username))
            }
        }
    }

    private func refuse(_ message: String) {
        Haptics.warning()
        problem = message
    }

    private static func message(_ error: Error, _ username: String) -> String {
        switch error {
        case SpaceError.NotFound, SpaceError.UsernameInvalid: Strings.noOneHasUsername
        case SpaceError.SelfFriend: Strings.thatsYou
        case SpaceError.FriendNotReady: SpaceModel.friendNotReady(username)
        case SpaceError.FriendLimit: Strings.friendLimitReached
        default: SpaceRuntime.message(error)
        }
    }
}
