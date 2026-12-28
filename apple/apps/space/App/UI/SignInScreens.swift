import SwiftUI

struct WaitingScreen: View {
    let title: LocalizedStringKey

    var body: some View {
        VStack(spacing: Gap.lg) {
            ProgressView().controlSize(.large).tint(Ink.paper)
            Text(title).font(.spaceProseLarge).foregroundStyle(Ink.paper)
        }
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
    }
}

struct SignInAgainScreen: View {
    let email: String
    let signIn: () -> Void
    let logOut: () -> Void
    @State private var leaving = false

    var body: some View {
        NoticePage(
            title: "Sign in again",
            note: Text("Your sign-in ended. Sign in as \(email) to pick up where you left off.")
        ) {
            PrimaryAction(title: "Sign in again", action: signIn)
            QuietAction(title: "Log out") { leaving = true }
        }
        .logOutDialog(isPresented: $leaving, endsSessions: false, perform: logOut)
    }
}

struct FailedScreen: View {
    let message: String
    let retry: () -> Void
    let logOut: (() -> Void)?
    @State private var leaving = false

    var body: some View {
        NoticePage(title: "That didn't work", note: Text(message)) {
            PrimaryAction(title: "Try again", action: retry)
            if logOut != nil { QuietAction(title: "Log out") { leaving = true } }
        }
        .logOutDialog(isPresented: $leaving) { logOut?() }
    }
}

struct UnreachableScreen: View {
    let retry: () -> Void
    let logOut: () -> Void
    @State private var leaving = false

    var body: some View {
        NoticePage(title: "Couldn't reach your space.", note: nil) {
            PrimaryAction(title: "Try again") {
                Haptics.tap()
                retry()
            }
            QuietAction(title: "Log out") { leaving = true }
        }
        .logOutDialog(isPresented: $leaving, perform: logOut)
    }
}

private struct NoticePage<Actions: View>: View {
    let title: LocalizedStringKey
    let note: Text?
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: Gap.xs) {
            Spacer()
            VStack(spacing: Gap.md) {
                Text(title).font(.spaceHero).foregroundStyle(Ink.paper)
                    .accessibilityAddTraits(.isHeader)
                note?.font(.spaceLabel).foregroundStyle(Ink.dust)
            }
            .multilineTextAlignment(.center)
            Spacer()
            actions
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, SpaceMetrics.margin)
        .padding(.bottom, Gap.md)
        .transition(.opacity)
    }
}

extension View {
    func logOutDialog(
        isPresented: Binding<Bool>, endsSessions: Bool = true, perform: @escaping () -> Void
    ) -> some View {
        confirmationDialog(
            "Log out of Space?", isPresented: isPresented, titleVisibility: .visible
        ) {
            Button("Log out", role: .destructive, action: perform)
        } message: {
            if endsSessions {
                Text("This signs you out of Space on the web and on your other devices too.")
            }
        }
    }
}
