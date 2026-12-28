import EnteComponents
import SwiftUI

struct AccountRoot: View {
    let model: SpaceModel
    let runtime: SpaceRuntime

    var body: some View {
        EnteTheme(app: .space) {
            ZStack {
                Ink.canvas.ignoresSafeArea()
                page
            }
            .animation(.settle, value: runtime.stage)
        }
        .task { await runtime.open() }
    }

    @ViewBuilder private var page: some View {
        switch runtime.stage {
        case .starting:
            EmptyView()
        case .welcome:
            WelcomeScreen(title: "Create your Space") {
                Haptics.tap()
                Task { await runtime.createAccount() }
            } more: {
                SecondaryAction(title: "Log in") {
                    Haptics.tap()
                    Task { await runtime.signIn() }
                }
            }
        case .unfinishedSignup(let pending):
            UnfinishedSignup(runtime: runtime, pending: pending)
        case .authenticating(let form):
            AuthenticationPage(
                authentication: form, onBack: { runtime.changeEmail(form) },
                onClose: runtime.closePage
            )
            .id(ObjectIdentifier(form))
        case .recoveryKey(let login):
            NewRecoveryKey(runtime: runtime, login: login)
        case .settingUp:
            WaitingScreen(title: "Setting things up")
        case .profileSetup:
            ProfileSetup(model: model, profiles: runtime)
        case .home:
            SpaceShell(model: model, profiles: runtime)
        case .leaving:
            WaitingScreen(title: "Logging out")
        case .signInAgain(let login):
            SignInAgainScreen(
                email: login.email, signIn: runtime.signInAgain,
                logOut: { Task { await runtime.logOut() } })
        case .failed(let failure):
            FailedScreen(
                message: failure.message, retry: { Task { await failure.retry() } },
                logOut: runtime.hasSavedLogin ? { Task { await runtime.logOut() } } : nil)
        }
    }
}
