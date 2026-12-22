import EnteAccounts
import EnteComponents
import EnteKeychain
import SwiftUI

@main
struct PhotosLabApp: App {
    @StateObject private var account = AccountModel(
        store: makeLoginStore(), server: ProcessInfo.processInfo.environment["ENTE_API_ORIGIN"])
    @AppStorage("appearance") private var theme = ThemeMode.system

    private static func makeLoginStore() -> LoginStore {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String,
            let group = info?["AccountKeychainGroup"] as? String,
            let appGroup = info?["AccountAppGroup"] as? String
        else { preconditionFailure("Missing Photos Lab account configuration") }
        return LoginStore(
            package: "io.ente.photos", version: version,
            // TODO: Switch to a dedicated Photos Lab callback once Accounts web accepts it.
            passkeyRedirect: "ente-cli://passkey",
            keychain: Keychain(group: group, access: .afterFirstUnlock),
            appGroup: appGroup)
    }

    var body: some Scene {
        WindowGroup {
            EnteTheme(app: .photos) {
                AccountRoot(account: account, theme: $theme)
            }
            .preferredColorScheme(theme.colorScheme)
            .task { if account.snapshot == nil { await account.restore() } }
        }
    }
}
