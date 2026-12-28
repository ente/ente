import EnteAccounts
import EnteComponents
import EnteKeychain
import SwiftUI

@main
struct PhotosLabApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var account: AccountModel
    @StateObject private var gallery: LocalGalleryModel
    @AppStorage("appearance") private var theme = ThemeMode.system

    init() {
        installAbortPanicHook()
        let loginStore = Self.makeLoginStore()
        let server = ProcessInfo.processInfo.environment["ENTE_API_ORIGIN"]
        _account = StateObject(wrappedValue: AccountModel(store: loginStore, server: server))
        _gallery = StateObject(wrappedValue: LocalGalleryModel())

        let title = UIFont.preferredFont(forTextStyle: .largeTitle)
        let heavy = title.fontDescriptor
            .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.heavy]])
            .withDesign(.rounded)
        guard let heavy else { return }
        UINavigationBar.appearance().largeTitleTextAttributes = [
            .font: UIFont(descriptor: heavy, size: 0)
        ]
    }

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
                AccountRoot(account: account, gallery: gallery, theme: $theme)
            }
            .onAppear { show(theme) }
            .onChange(of: theme) { show($0, fade: 0.3) }
            .onChange(of: scenePhase) { phase in
                if phase == .active {
                    gallery.handleForegroundResume()
                }
            }
            .task {
                if account.snapshot == nil { await account.restore() }
                _ = await gallery.library.staging.reclaimPriorRunsOnce()
            }
        }
    }

    // An open sheet ignores preferredColorScheme when it goes back to following the system.
    private func show(_ theme: ThemeMode, fade: TimeInterval = 0) {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                UIView.transition(with: window, duration: fade, options: .transitionCrossDissolve) {
                    window.overrideUserInterfaceStyle = UIUserInterfaceStyle(theme.colorScheme)
                }
            }
        }
    }
}
