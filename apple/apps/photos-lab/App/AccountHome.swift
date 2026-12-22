import EnteAccounts
import EnteComponents
import SwiftUI

private func customServer(_ server: String) -> String? {
    server == LoginStore.defaultServer ? nil : server
}

struct AccountHome: View {
    @Environment(\.entePalette) private var palette
    @ObservedObject var account: AccountModel
    let login: SavedLogin
    @Binding var theme: ThemeMode
    @State private var menu = false
    @State private var settings = false

    var body: some View {
        NavigationStack {
            GeometryReader { size in
                ZStack(alignment: .leading) {
                    VStack(spacing: 0) {
                        HStack {
                            IconAction(action: { menu = true }) {
                                Image(systemName: "line.3.horizontal")
                            }
                            .accessibilityLabel(Strings.openMenu)
                            Text(Strings.appName).font(
                                EnteTypography.display2)
                            Spacer()
                        }.padding(.horizontal, EnteSpacing.md).frame(minHeight: 60)
                        IllustratedPage(
                            Strings.emptyLibrary,
                            message: Strings.signedInAs(login.email)
                        ) {
                            Image(systemName: "photo").font(.system(size: 80)).foregroundStyle(
                                palette.primary)
                        } actions: {
                        } footer: {
                        }
                    }
                    .accessibilityHidden(menu)
                    if menu {
                        Color.black.opacity(0.35).ignoresSafeArea().onTapGesture { menu = false }
                        drawer.frame(width: min(360, size.size.width * 0.86))
                            .background(palette.background.ignoresSafeArea())
                            .transition(.move(edge: .leading))
                    }
                }
                .animation(.easeInOut(duration: EnteMotion.quick), value: menu)
            }
            .background(palette.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $settings) {
                AccountSettings(account: account, login: login, theme: $theme)
            }
        }
    }

    private var drawer: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: EnteSpacing.lg) {
                HStack {
                    Text(Strings.accounts).font(EnteTypography.display2)
                    Spacer()
                    IconAction(action: { menu = false }) { Image(systemName: "xmark") }
                        .accessibilityLabel(Strings.closeMenu)
                }
                AccountList(account: account) { menu = false }
                if let pending = account.snapshot?.signup {
                    PendingAccount(account: account, pending: pending)
                }
                MenuGroup {
                    MenuRow(Strings.addAccount, leading: { Image(systemName: "plus") }) {
                        account.addAccount()
                    }
                }
                MenuGroup {
                    MenuRow(
                        Strings.settings, leading: { Image(systemName: "gearshape") },
                        showsChevron: true
                    ) {
                        menu = false
                        settings = true
                    }
                }
            }.padding(EnteSpacing.lg)
        }
        .accessibilityAction(.escape) { menu = false }
    }
}

struct AccountList: View {
    @Environment(\.entePalette) private var palette
    @ObservedObject var account: AccountModel
    let close: () -> Void

    var body: some View {
        ForEach(account.logins, id: \.id) { login in
            let selected = account.activeLogin?.id == login.id
            Button {
                close()
                if !selected { Task { await account.select(login) } }
            } label: {
                HStack(spacing: EnteSpacing.xs) {
                    InfoRow(
                        login.email,
                        subtitle: customServer(login.server)
                    ) {
                        Avatar(login.email, size: .large)
                    }
                    if login.paused {
                        Text(Strings.logInAgain).foregroundStyle(palette.primary)
                            .padding(.trailing, EnteSpacing.lg)
                    } else if selected {
                        Image(systemName: "checkmark").foregroundStyle(palette.primary)
                            .padding(.trailing, EnteSpacing.lg)
                    }
                }
                .background(
                    selected ? palette.primarySurface : palette.surface,
                    in: RoundedRectangle(cornerRadius: EnteRadius.large))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                login.paused
                    ? Strings.logInAgainAs(login.email)
                    : selected ? Strings.signedInAs(login.email) : Strings.switchTo(login.email)
            )
            .accessibilityValue(login.server)
            .accessibilityAddTraits(selected ? .isSelected : [])
            if login.paused { LogoutButton(account: account, login: login) }
        }
    }
}

struct PendingAccount: View {
    @ObservedObject var account: AccountModel
    let pending: PendingSignup
    @State private var discard = false

    var body: some View {
        VStack(spacing: EnteSpacing.md) {
            Text(Strings.finishSignup).font(EnteTypography.heading2)
            Text(pending.email).font(EnteTypography.bodyBold)
            if let server = customServer(pending.server) {
                Text(server).font(EnteTypography.mini)
            }
            ActionButton(Strings.resumeSignup, action: account.resumeSignup)
            if account.logins.isEmpty {
                ActionButton(Strings.logInInstead, variant: .secondary, action: account.addAccount)
            }
            ActionButton(Strings.discardSignup, variant: .criticalText) { discard = true }
                .confirmationDialog(
                    Strings.discardSignupFor(pending.email),
                    isPresented: $discard, titleVisibility: .visible
                ) {
                    Button(Strings.discardChanges, role: .destructive) {
                        Task { await account.logout(pending.id) }
                    }
                } message: {
                    Text(
                        Strings.discardSignupDescription
                    )
                }
        }.padding(EnteSpacing.lg)
    }
}
