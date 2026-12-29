import EnteComponents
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
            Text(Strings.welcomeTitle)
                .font(.spaceLead)
                .foregroundStyle(Ink.paper)
            Text(Strings.welcomeSubtitle)
                .font(.spaceName)
                .foregroundStyle(Ink.dust)
            Spacer()
            ActionButton(Strings.createSpace, action: onCreate)
            ActionButton(Strings.logIn, variant: .secondary, action: onSignIn)
        }
        .multilineTextAlignment(.center)
        .padding(SpaceMetrics.margin)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

struct WaitingScreen: View {
    let title: String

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
    let title: String
    var note: Text?
    let actionTitle: String
    let action: () -> Void
    var endsSessions = true
    var logOut: (() -> Void)?
    @State private var leaving = false

    var body: some View {
        VStack(spacing: Gap.sm) {
            Spacer()
            VStack(spacing: Gap.md) {
                Text(title).font(.spaceHero).foregroundStyle(Ink.paper)
                    .accessibilityAddTraits(.isHeader)
                note?.font(.spaceLabel).foregroundStyle(Ink.dust)
            }
            .multilineTextAlignment(.center)
            Spacer()
            ActionButton(actionTitle) {
                Haptics.tap()
                action()
            }
            if logOut != nil {
                ActionButton(
                    Strings.logOut, variant: .link, size: .small, density: .compact
                ) { leaving = true }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, SpaceMetrics.margin)
        .padding(.bottom, Gap.md)
        .transition(.opacity)
        .logOutDialog(isPresented: $leaving, endsSessions: endsSessions) { logOut?() }
    }
}
