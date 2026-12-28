import EnteAccounts
import EnteComponents
import SwiftUI

struct AccountHome: View {
    @Environment(\.entePalette) private var palette
    @ObservedObject var account: AccountModel
    @ObservedObject var gallery: LocalGalleryModel
    let login: SavedLogin
    @Binding var theme: ThemeMode
    @State private var settings = false
    @State private var afterSettings: (() -> Void)?

    var body: some View {
        NavigationStack {
            Group {
                if gallery.readAccess.canRead && !gallery.items.isEmpty {
                    LocalGalleryGridView(gallery: gallery, email: login.email)
                } else {
                    emptyHome
                }
            }
            .toolbar {
                PlainToolbarItem(placement: .navigationBarLeading) { Wordmark(height: 28) }
                PlainToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        settings = true
                    } label: {
                        Avatar(login.email, size: .large).padding(6).glassCircle()
                    }
                    .accessibilityLabel(Strings.accounts)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .task {
            if gallery.readAccess.canRead && gallery.items.isEmpty && !gallery.isSyncing {
                await gallery.syncNow()
            }
        }
        .sheet(
            isPresented: $settings,
            onDismiss: {
                afterSettings?()
                afterSettings = nil
            }
        ) {
            AccountSettings(account: account, login: login, theme: $theme) { action in
                afterSettings = action
                settings = false
            }
        }
    }

    private var emptyHome: some View {
        VStack(spacing: EnteSpacing.md) {
            IllustratedPage(
                Strings.emptyLibrary, message: Strings.signedInAs(login.email), alignment: .bottom
            ) {
                Image("Ducky").resizable().scaledToFit()
            }
            if gallery.readAccess == .denied || gallery.readAccess == .restricted {
                Text(Strings.photosAccessDenied)
                    .font(EnteTypography.mini)
                    .foregroundStyle(palette.mutedText)
                ActionButton(Strings.openSettings, variant: .secondary) {
                    Task { await gallery.openSettings() }
                }
                .padding(.horizontal, EnteSpacing.xl)
            } else if gallery.readAccess.canRead {
                ActionButton(Strings.syncPhotos, variant: .secondary) {
                    Task { await gallery.syncNow() }
                }
                .padding(.horizontal, EnteSpacing.xl)
            } else {
                ActionButton(Strings.connectPhotos, variant: .secondary) {
                    Task { await gallery.requestAccessAndSync() }
                }
                .padding(.horizontal, EnteSpacing.xl)
            }
        }
        .padding(.bottom, 40)
        .background { Mosaic().padding(.horizontal, 2.5).ignoresSafeArea(edges: .bottom) }
        .background(palette.background.ignoresSafeArea())
    }
}

struct AccountChooser: View {
    @ObservedObject var account: AccountModel

    var body: some View {
        if account.logins.isEmpty, let pending = account.snapshot?.signup {
            UnfinishedSignup(account: account, pending: pending)
        } else {
            NavigationStack {
                List {
                    AccountList(account: account) { $0() }
                }
                .doodleList()
                .navigationTitle(Strings.chooseAccount)
            }
        }
    }
}

struct AccountList: View {
    @Environment(\.entePalette) private var palette
    @ObservedObject var account: AccountModel
    let leave: (@escaping () -> Void) -> Void

    var body: some View {
        ListSection {
            ForEach(account.logins.filter { $0.id != account.activeLogin?.id }, id: \.id) { login in
                if login.paused {
                    AccountRow(
                        email: login.email,
                        detail: details(Strings.logInAgain, server: login.server),
                        label: Strings.logInAgainAs(login.email),
                        removal: .init(
                            action: Strings.logout, question: Strings.logOutOf(login.email)
                        ) { Task { await account.logout(login.id) } }
                    ) { leave { account.reauthenticate(login) } }
                } else {
                    AccountRow(
                        email: login.email, detail: details(server: login.server),
                        label: Strings.switchTo(login.email)
                    ) { leave { Task { await account.select(login) } } }
                }
            }
            if let pending = account.snapshot?.signup {
                AccountRow(
                    email: pending.email,
                    detail: details(Strings.finishSignup, server: pending.server),
                    label: Strings.resumeSignup,
                    removal: .init(
                        action: Strings.discardSignup,
                        question: Strings.discardSignupFor(pending.email),
                        message: Strings.discardSignupDescription
                    ) { Task { await account.logout(pending.id) } }
                ) { leave(account.resumeSignup) }
            }
            Button {
                leave(account.addAccount)
            } label: {
                TileLabel(Strings.addAccount, symbol: "plus", color: palette.primaryDark)
            }
        }
    }

    private func details(_ status: String? = nil, server: String) -> String {
        [status, customServer(server)].compactMap { $0 }.joined(separator: " · ")
    }
}

func customServer(_ server: String) -> String? {
    server == LoginStore.defaultServer ? nil : server
}

private struct AccountRow: View {
    struct Removal {
        let action: String
        let question: String
        var message: String?
        let perform: () -> Void
    }

    @Environment(\.entePalette) private var palette
    let email: String
    let detail: String
    let label: String
    var removal: Removal?
    let open: () -> Void
    @State private var confirming = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                AccountLabel(email: email, detail: detail, dimmed: removal != nil)
            }
            .accessibilityLabel(label)
            .accessibilityValue(detail)
            if let removal {
                Menu {
                    Button(removal.action, role: .destructive) { confirming = true }
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(palette.mutedText)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(Strings.moreOptions(email))
                .confirmation(
                    removal.question, isPresented: $confirming, message: removal.message,
                    action: removal.action, perform: removal.perform)
            }
        }
        .buttonStyle(.borderless)
    }
}

struct AccountLabel: View {
    @Environment(\.entePalette) private var palette
    let email: String
    let detail: String
    var size = AvatarSize.large
    var dimmed = false

    var body: some View {
        HStack(spacing: EnteSpacing.md) {
            Avatar(email, size: size).opacity(dimmed ? 0.5 : 1).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(email).lineLimit(2)
                    .font(size == .contact ? EnteTypography.heading2 : EnteTypography.body)
                    .foregroundStyle(palette.text)
                if !detail.isEmpty {
                    Text(detail).font(EnteTypography.mini).foregroundStyle(palette.mutedText)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 40)
        .contentShape(Rectangle())
    }
}

private struct UnfinishedSignup: View {
    @Environment(\.entePalette) private var palette
    @ObservedObject var account: AccountModel
    let pending: PendingSignup
    @State private var discard = false

    var body: some View {
        AccountPage(title: Strings.finishSignup, leading: nil, hero: true) {
            VStack(alignment: .leading, spacing: EnteSpacing.xs) {
                Text(pending.email)
                if let server = customServer(pending.server) {
                    Text(server).font(EnteTypography.mini)
                }
            }
            .foregroundStyle(palette.mutedText)
        } actions: {
            ActionButton(Strings.resumeSignup, action: account.resumeSignup)
            ActionButton(Strings.logInInstead, variant: .secondary, action: account.addAccount)
            ActionButton(Strings.discardSignup, variant: .criticalText) { discard = true }
                .confirmation(
                    Strings.discardSignupFor(pending.email), isPresented: $discard,
                    message: Strings.discardSignupDescription, action: Strings.discardSignup
                ) { Task { await account.logout(pending.id) } }
        }
    }
}
