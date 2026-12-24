import EnteAccounts
import EnteComponents
import SwiftUI

struct NewRecoveryKey: View {
    @Environment(\.entePalette) private var palette
    @ObservedObject var account: AccountModel
    let login: SavedLogin
    @State private var words: String?
    @State private var failure: String?
    @State private var confirming = false

    var body: some View {
        AccountPage(title: Strings.recoveryKey, leading: nil) {
            if let words {
                ProtectedRecoveryKey(words: words)
            } else if let failure {
                Text(failure).foregroundStyle(palette.danger)
            }
        } actions: {
            if failure == nil {
                ActionButton(Strings.continueLabel) { confirming = true }
                    .disabled(words == nil)
                    .confirmation(
                        Strings.savedRecoveryKeyQuestion, isPresented: $confirming,
                        message: Strings.recoveryKeyOnForgotPassword,
                        action: Strings.confirmSavedRecoveryKey, role: nil,
                        perform: account.dismissNewRecoveryKey)
            } else {
                ActionButton(Strings.retry) { failure = nil }
            }
        }
        .task(id: failure == nil) {
            guard failure == nil else { return }
            do { words = try await account.recoveryWords(for: login) } catch {
                failure = AccountModel.storageMessage(error)
            }
        }
    }
}
