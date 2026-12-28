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
                    Text("Add a friend").font(.spaceTitle).foregroundStyle(Ink.paper)
                        .accessibilityAddTraits(.isHeader)
                    Text("Ask for their Space username.").font(.spaceLabel)
                        .foregroundStyle(Ink.dust)
                }

                VStack(alignment: .leading, spacing: Gap.sm) {
                    UsernameInput(
                        username: $username, tint: problem == nil ? Ink.dust : Ink.ember,
                        autofocus: true, submitLabel: .send, submit: send
                    )
                    .disabled(sending)
                    if let problem {
                        Text(problem).font(.spaceSmall).foregroundStyle(Ink.ember)
                            .padding(.leading, Gap.xs)
                            .transition(.opacity)
                    }
                }

                if sending {
                    ProgressView().tint(Ink.paper).frame(maxWidth: .infinity, minHeight: 56)
                } else {
                    PrimaryAction(title: "Send request", enabled: ready, action: send)
                }

                HStack(spacing: Gap.md) {
                    Text("Friends can add you as @\(model.me.username)")
                        .font(.spaceLabel)
                        .foregroundStyle(Ink.dust)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(action: copy) {
                        Text("Copy")
                            .font(.spaceLabel)
                            .foregroundStyle(Ink.paper)
                            .padding(.horizontal, Gap.lg)
                            .frame(height: 44)
                            .background(Ink.lifted, in: Capsule())
                    }
                    .buttonStyle(.press)
                    .accessibilityLabel("Copy your username")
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
        .onChange(of: username) { withAnimation(.quick) { problem = nil } }
    }

    private func copy() {
        Haptics.tap()
        UIPasteboard.general.string = model.me.username
        ui.say(String(localized: "Username copied"), symbol: "doc.on.doc.fill")
    }

    private func send() {
        guard ready else { return }
        guard username != model.me.username else { return refuse(String(localized: "That's you.")) }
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
                        String(localized: "Request sent to @\(username)"),
                        symbol: "paperplane.fill", tint: Ink.leaf)
                case .friends:
                    ui.say(
                        String(localized: "You and @\(username) are friends now"),
                        symbol: "person.2.fill", tint: Ink.leaf)
                }
            } catch {
                refuse(Self.message(error, username))
            }
        }
    }

    private func refuse(_ message: String) {
        Haptics.warning()
        withAnimation(.quick) { problem = message }
    }

    private static func message(_ error: Error, _ username: String) -> String {
        switch error {
        case SpaceError.NotFound, SpaceError.UsernameInvalid:
            String(localized: "No one has that username.")
        case SpaceError.SelfFriend: String(localized: "That's you.")
        case SpaceError.FriendNotReady: SpaceModel.friendNotReady(username)
        case SpaceError.FriendLimit: String(localized: "You've reached the friend limit.")
        default: SpaceRuntime.message(error)
        }
    }
}
