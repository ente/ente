import EnteAccounts
import EnteComponents
import SwiftUI

struct AccountRoot: View {
    @Environment(\.entePalette) private var palette
    @ObservedObject var account: AccountModel
    @Binding var theme: ThemeMode

    var body: some View {
        VStack(spacing: 0) {
            if account.loading {
                ProgressView()
            } else {
                if account.revocationFailed {
                    Text(Strings.revocationFailed)
                    Button(Strings.dismiss) { account.revocationFailed = false }
                }
                if let form = account.authentication {
                    AuthenticationPage(authentication: form, onClose: account.closeForm)
                        .id(ObjectIdentifier(form))
                        .onReceive(form.$state) { state in
                            if state.step == .complete {
                                Task { await account.finishAuthentication(form) }
                            }
                        }
                } else if let login = account.activeLogin {
                    AccountHome(account: account, login: login, theme: $theme).id(
                        login.id)
                } else if let snapshot = account.snapshot {
                    ScrollView {
                        if !snapshot.logins.isEmpty {
                            AccountList(account: account) {}
                            ActionButton(Strings.addAccount, action: account.addAccount)
                        }
                        if let pending = snapshot.signup {
                            PendingAccount(account: account, pending: pending)
                        }
                    }.padding()
                } else {
                    ActionButton(Strings.tryAgain) { Task { await account.restore() } }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(palette.text)
        .background(palette.background.ignoresSafeArea())
        .alert(
            Strings.accounts,
            isPresented: Binding(
                get: { account.error != nil }, set: { if !$0 { account.error = nil } }),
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
}
