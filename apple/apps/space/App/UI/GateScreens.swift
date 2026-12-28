import SwiftUI

struct WelcomeScreen: View {
    let onCreate: () -> Void
    let onSignIn: () -> Void

    var body: some View {
        VStack(spacing: Gap.md) {
            Spacer()
            Image.space
                .resizable()
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: Corner.xl))
                .accessibilityHidden(true)
            Text("More social, less media.")
                .font(.spaceLead)
                .foregroundStyle(Ink.paper)
            Text("Everyday photos for your friends and family.")
                .font(.spaceName)
                .foregroundStyle(Ink.dust)
            Spacer()
            SpaceButton(title: "Create your Space", action: onCreate)
            SpaceButton(title: "Log in", style: .secondary, action: onSignIn)
        }
        .multilineTextAlignment(.center)
        .padding(SpaceMetrics.margin)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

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

struct NoticePage: View {
    let title: LocalizedStringKey
    var note: Text?
    let actionTitle: LocalizedStringKey
    let action: () -> Void
    var endsSessions = true
    var logOut: (() -> Void)?
    @State private var leaving = false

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
            SpaceButton(title: actionTitle) {
                Haptics.tap()
                action()
            }
            if logOut != nil {
                SpaceButton(title: "Log out", style: .quiet) { leaving = true }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, SpaceMetrics.margin)
        .padding(.bottom, Gap.md)
        .transition(.opacity)
        .logOutDialog(isPresented: $leaving, endsSessions: endsSessions) { logOut?() }
    }
}
