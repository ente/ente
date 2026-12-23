import EnteAccounts
import EnteComponents
import SwiftUI

struct AccountRoot: View {
    @Environment(\.entePalette) private var palette
    @ObservedObject var account: AccountModel
    @Binding var theme: ThemeMode

    var body: some View {
        ZStack {
            if let login = account.activeLogin {
                if account.showsNewRecoveryKey {
                    NewRecoveryKey(account: account, login: login).id(login.id)
                } else {
                    AccountHome(account: account, login: login, theme: $theme).id(login.id)
                }
            } else if account.hasAccounts {
                AccountChooser(account: account)
            } else if let form = account.authentication {
                page(for: form)
            } else if let error = account.error {
                VStack(spacing: EnteSpacing.lg) {
                    Text(error.message).multilineTextAlignment(.center)
                    ActionButton(Strings.tryAgain) { Task { await account.restore() } }
                }.padding(EnteSpacing.lg)
            } else {
                Wordmark(height: 40)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(palette.text)
        .background(palette.background.ignoresSafeArea())
        .disabled(account.loading)
        .fullScreenCover(item: .constant(form)) { page(for: $0.authentication) }
        .alert(
            Strings.accounts,
            isPresented: Binding(
                get: {
                    account.error != nil && (account.hasAccounts || account.authentication != nil)
                },
                set: { if !$0 { account.dismissError() } }),
            presenting: account.error
        ) { failure in
            if let login = failure.damagedLogin {
                Button(Strings.remove, role: .destructive) {
                    Task { await account.logout(login.id) }
                }
                Button(Strings.cancel, role: .cancel) {}
            } else {
                Button(Strings.ok, role: .cancel) {}
            }
        } message: { failure in
            Text(failure.message)
        }
    }

    private var form: Form? {
        account.hasAccounts ? account.authentication.map(Form.init) : nil
    }

    private func page(for form: Authentication) -> some View {
        AuthenticationPage(
            authentication: form, dismissible: account.hasAccounts, onBack: account.changeEmail,
            onClose: account.closeForm
        )
        .id(ObjectIdentifier(form))
    }
}

// Changing the email replaces the form without dismissing its cover.
private struct Form: Identifiable {
    let authentication: Authentication
    var id: Bool { true }
}
