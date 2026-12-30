import EnteAccounts
import EnteAccountsUI
import EnteComponents
import SwiftUI
import UIKit
import UniformTypeIdentifiers

public struct AccountPage<Content: View, Actions: View>: View {
    @Environment(\.entePalette) private var palette
    private let title: String
    private let leading: Leading?
    private let content: Content
    private let actions: Actions

    public struct Leading {
        let label: String
        let image: String
        let action: () -> Void

        public static func back(_ action: @escaping () -> Void) -> Leading {
            Leading(label: FlowStrings.back, image: "chevron.backward", action: action)
        }
        public static func close(_ action: @escaping () -> Void) -> Leading {
            Leading(label: FlowStrings.close, image: "xmark", action: action)
        }
    }

    public init(
        title: String,
        leading: Leading?,
        @ViewBuilder content: () -> Content,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.leading = leading
        self.content = content()
        self.actions = actions()
    }

    public var body: some View {
        NavigationStack {
            FormPage(title, header: EmptyView?.none) {
                content
            } actions: {
                actions
            }
            .background(palette.background.ignoresSafeArea())
            .toolbar {
                if let leading {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(action: leading.action) { Image(systemName: leading.image) }
                            .accessibilityLabel(leading.label)
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

@available(iOS 17.0, *)
public struct AuthenticationPage: View {
    private let authentication: Authentication
    @Environment(\.entePalette) private var palette
    @State private var resendInSeconds = 0
    @State private var passwordFocusRequest = 0
    private let onBack: () -> Void
    private let onClose: () -> Void

    public init(
        authentication: Authentication,
        onBack: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.authentication = authentication
        self.onBack = onBack
        self.onClose = onClose
    }

    public var body: some View {
        let state = authentication.state
        AccountPage(
            title: title,
            leading: authentication.returnsToEmail ? .back(onBack) : .close(onClose)
        ) {
            fields.disabled(!state.editable)
            if let error = state.error, state.fieldError == nil {
                Text(error.message).foregroundStyle(palette.danger)
            }
            if state.codesResent > 0 && resendInSeconds > 0 {
                Text(FlowStrings.codeResent).foregroundStyle(palette.mutedText)
            }
        } actions: {
            if authentication.needsOtherMode {
                ActionButton(
                    authentication.mode == .signup
                        ? FlowStrings.logInLabel : FlowStrings.signUp
                ) {
                    authentication.switchMode()
                    authentication.submit()
                }
            } else if state.error == .restartRequired {
                ActionButton(
                    authentication.returnsToEmail ? FlowStrings.startAgain : FlowStrings.goBack,
                    action: authentication.returnsToEmail ? onBack : onClose)
            } else {
                ActionButton(
                    actionTitle, loading: state.busy && authentication.canSubmit,
                    action: authentication.submit
                )
                .disabled(!authentication.canSubmit)
            }
        }
    }

    @ViewBuilder private var fields: some View {
        let state = authentication.state
        switch state.step {
        case .resume: Text(state.email)
        case .email:
            InputField(
                text: Binding(
                    get: { authentication.state.email }, set: { authentication.updateEmail($0) }),
                placeholder: FlowStrings.emailHint,
                message: state.emailError, state: state.emailError == nil ? .normal : .error
            )
            .textContentType(.username).keyboardType(.emailAddress)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .submitLabel(authentication.mode == .login ? .next : .go)
            .onSubmit {
                if authentication.mode == .login && !authentication.canSubmit {
                    passwordFocusRequest += 1
                } else {
                    authentication.submit()
                }
            }
            if authentication.mode == .login {
                PasswordField(
                    text: Binding(
                        get: { authentication.state.password },
                        set: { authentication.updatePassword($0) }),
                    placeholder: FlowStrings.enterYourPasswordHint,
                    message: state.passwordError,
                    state: state.passwordError == nil ? .normal : .error,
                    focusTrigger: passwordFocusRequest,
                    onSubmit: authentication.submit
                )
            } else {
                SignupConsent(
                    agreed: Binding(
                        get: { authentication.state.agreedToTerms },
                        set: { authentication.agreeToTerms($0) }))
            }
        case .password:
            Text(state.email).foregroundStyle(palette.mutedText)
            PasswordField(
                text: Binding(
                    get: { authentication.state.password },
                    set: { authentication.updatePassword($0) }),
                placeholder: FlowStrings.enterYourPasswordHint,
                message: state.passwordError, state: state.passwordError == nil ? .normal : .error,
                autofocus: true, onSubmit: authentication.submit)
        case .emailCode:
            EmailVerificationFields(
                email: state.email, code: code, error: state.fieldError,
                resendInSeconds: resendInSeconds, onResend: authentication.resendCode
            )
            .task(id: state.codesResent) { await countDownToResend() }
        case .secondFactor(let authenticator, let url):
            if authenticator {
                Text(FlowStrings.enterCodeHint)
                VerificationCodeField(
                    FlowStrings.verificationCode, code: code, error: state.fieldError)
            }
            if let url {
                Link(destination: url) {
                    TileLabel(
                        FlowStrings.verifyWithPasskey, symbol: "person.badge.key.fill",
                        color: .blue)
                }
                Text(FlowStrings.passkeyInstructions).foregroundStyle(palette.mutedText)
                if authenticator {
                    ActionButton(
                        FlowStrings.checkStatus, variant: .link,
                        action: authentication.checkPasskey)
                }
            }
        case .newPassword:
            PasswordExplanation(isNewAccount: true)
            NewPasswordFields(
                password: Binding(
                    get: { authentication.state.password },
                    set: { authentication.updatePassword($0) }),
                confirmation: Binding(
                    get: { authentication.state.confirmation },
                    set: { authentication.updateConfirmation($0) }),
                requirement: authentication.state.passwordTooShort
                    ? FlowStrings.minimumPasswordLength(Authentication.minimumPasswordLength)
                    : nil,
                strength: nil, onSubmit: authentication.submit)
        case .retrySave:
            Text(FlowStrings.retrySavingDescription)
        }
    }

    private var code: Binding<String> {
        Binding(get: { authentication.state.code }, set: { authentication.updateCode($0) })
    }

    private func countDownToResend() async {
        let end = Date.now.addingTimeInterval(30)
        repeat {
            resendInSeconds = max(0, Int(end.timeIntervalSinceNow.rounded(.up)))
            try? await Task.sleep(for: .seconds(1))
        } while resendInSeconds > 0 && !Task.isCancelled
    }

    private var title: String {
        switch authentication.state.step {
        case .resume:
            authentication.mode == .login ? FlowStrings.logInAgain : FlowStrings.resumeSignup
        case .email:
            authentication.mode == .login
                ? FlowStrings.loginToEnte : FlowStrings.createAccountTitle
        case .password: FlowStrings.logInLabel
        case .emailCode: FlowStrings.verifyEmail
        case .secondFactor: FlowStrings.twoFactorAuthTitle
        case .newPassword: FlowStrings.createPassword
        case .retrySave: FlowStrings.saveAccount
        }
    }

    private var actionTitle: String {
        switch authentication.state.step {
        case .retrySave: FlowStrings.retrySaving
        case .resume: FlowStrings.retry
        case .password: FlowStrings.logInLabel
        case .emailCode: FlowStrings.verify
        case .secondFactor(let authenticator, _):
            authenticator ? FlowStrings.verify : FlowStrings.checkStatus
        case .email:
            authentication.mode == .login ? FlowStrings.logInLabel : FlowStrings.continueLabel
        case .newPassword: FlowStrings.createAccount
        }
    }
}

public struct NewRecoveryKeyPage: View {
    @Environment(\.entePalette) private var palette
    @Environment(\.scenePhase) private var scenePhase
    private let loadWords: () async throws -> String
    private let errorMessage: (Error) -> String
    private let onConfirmed: () -> Void
    private let neutral: Bool
    @State private var words: String?
    @State private var failure: String?
    @State private var confirming = false
    @State private var sharing = false

    public init(
        neutral: Bool = false,
        loadWords: @escaping () async throws -> String,
        errorMessage: @escaping (Error) -> String,
        onConfirmed: @escaping () -> Void
    ) {
        self.neutral = neutral
        self.loadWords = loadWords
        self.errorMessage = errorMessage
        self.onConfirmed = onConfirmed
    }

    public var body: some View {
        AccountPage(title: FlowStrings.recoveryKey, leading: nil) {
            if let words {
                RecoveryKeyView(
                    words: words, neutral: neutral,
                    onCopy: {
                        UIPasteboard.general.setItems(
                            [[UTType.plainText.identifier: words]],
                            options: [
                                .localOnly: true,
                                .expirationDate: Date().addingTimeInterval(60),
                            ])
                    },
                    onSave: { sharing = true }
                )
                .opacity(scenePhase == .active ? 1 : 0)
                .sheet(isPresented: $sharing) { ShareKeySheet(words: words) }
            } else if let failure {
                Text(failure).foregroundStyle(palette.danger)
            }
        } actions: {
            if failure == nil {
                ActionButton(FlowStrings.continueLabel) { confirming = true }
                    .disabled(words == nil)
                    .confirmation(
                        FlowStrings.savedRecoveryKeyQuestion, isPresented: $confirming,
                        message: FlowStrings.recoveryKeyOnForgotPassword,
                        action: FlowStrings.confirmSavedRecoveryKey, role: nil,
                        perform: onConfirmed)
            } else {
                ActionButton(FlowStrings.retry) { failure = nil }
            }
        }
        .task(id: failure == nil) {
            guard failure == nil else { return }
            do { words = try await loadWords() } catch { failure = errorMessage(error) }
        }
    }
}

private struct ShareKeySheet: UIViewControllerRepresentable {
    let words: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [words], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

public struct UnfinishedSignupPage: View {
    @Environment(\.entePalette) private var palette
    private let pending: PendingSignup
    private let onResume: () -> Void
    private let onDiscard: () -> Void
    private let onClose: () -> Void
    @State private var discard = false

    public init(
        pending: PendingSignup,
        onResume: @escaping () -> Void,
        onDiscard: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.pending = pending
        self.onResume = onResume
        self.onDiscard = onDiscard
        self.onClose = onClose
    }

    public var body: some View {
        AccountPage(title: FlowStrings.finishSignup, leading: .close(onClose)) {
            Text(pending.email).foregroundStyle(palette.mutedText)
        } actions: {
            ActionButton(FlowStrings.resumeSignup, action: onResume)
            ActionButton(FlowStrings.discardSignup, variant: .criticalText) { discard = true }
                .confirmation(
                    FlowStrings.discardSignupFor(pending.email), isPresented: $discard,
                    message: FlowStrings.discardSignupDescription,
                    action: FlowStrings.discardSignup, perform: onDiscard)
        }
    }
}
