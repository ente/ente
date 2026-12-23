import EnteAccountsUI
import EnteComponents
import SwiftUI
import UIKit

struct AuthenticationPage: View {
    @ObservedObject var authentication: Authentication
    @Environment(\.entePalette) private var palette
    @State private var keyboardVisible = false
    @State private var resendInSeconds = 0
    let dismissible: Bool
    let onBack: () -> Void
    let onClose: () -> Void

    var body: some View {
        let state = authentication.state
        let showsModePrompt =
            authentication.allowsSignup && state.step == .email && !keyboardVisible
            && !authentication.needsOtherMode
        AccountPage(
            title: title,
            leading: authentication.returnsToEmail
                ? .back(onBack) : dismissible || state.step != .email ? .close(onClose) : nil,
            hero: state.step == .email && !keyboardVisible
        ) {
            fields.disabled(!state.editable)
            if let error = state.error, state.fieldError == nil {
                Text(error.message).foregroundStyle(palette.danger)
                    .accessibilityIdentifier("authentication.error")
            }
            if state.codesResent > 0 && resendInSeconds > 0 {
                Text(Strings.codeResent).foregroundStyle(palette.mutedText)
            }
        } actions: {
            if authentication.needsOtherMode {
                ActionButton(
                    authentication.mode == .signup ? Strings.logInLabel : Strings.signUp
                ) {
                    authentication.switchMode()
                    authentication.submit()
                }
            } else if state.error == .restartRequired {
                ActionButton(
                    authentication.returnsToEmail ? Strings.startAgain : Strings.goBack,
                    action: authentication.returnsToEmail ? onBack : onClose)
            } else {
                ActionButton(
                    actionTitle, loading: state.busy && authentication.canSubmit,
                    action: authentication.submit
                )
                .disabled(!authentication.canSubmit)
            }
            if showsModePrompt {
                HStack(spacing: EnteSpacing.xs) {
                    Text(
                        authentication.mode == .signup
                            ? Strings.alreadyHaveAnAccount : Strings.dontHaveAnAccount
                    )
                    .foregroundStyle(palette.mutedText)
                    ActionButton(
                        authentication.mode == .signup ? Strings.logInLabel : Strings.signUp,
                        variant: .link,
                        size: .small,
                        action: authentication.switchMode
                    )
                    .disabled(!state.editable)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)
        ) { _ in keyboardVisible = true }
        .onReceive(
            NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
        ) { _ in keyboardVisible = false }
    }

    @ViewBuilder private var fields: some View {
        let state = authentication.state
        switch state.step {
        case .resume: Text(state.email)
        case .email:
            InputField(
                text: Binding(
                    get: { authentication.state.email }, set: { authentication.updateEmail($0) }),
                placeholder: Strings.emailHint,
                message: state.fieldError, state: state.fieldError == nil ? .normal : .error
            )
            .textContentType(.username).keyboardType(.emailAddress)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .submitLabel(.go)
            .onSubmit(authentication.submit)
            if authentication.mode == .signup {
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
                placeholder: Strings.enterYourPasswordHint,
                message: state.fieldError, state: state.fieldError == nil ? .normal : .error,
                autofocus: true, onSubmit: authentication.submit)
        case .emailCode:
            EmailVerificationFields(
                email: state.email, code: code, error: state.fieldError,
                resendInSeconds: resendInSeconds, onResend: authentication.resendCode
            )
            .task(id: state.codesResent) { await countDownToResend() }
        case .secondFactor(let authenticator, let url):
            if authenticator {
                Text(Strings.enterCodeHint)
                VerificationCodeField(
                    Strings.verificationCode, code: code, error: state.fieldError)
            }
            if let url {
                Link(destination: url) {
                    TileLabel(
                        Strings.verifyWithPasskey, symbol: "person.badge.key.fill",
                        color: .blue)
                }
                Text(Strings.passkeyInstructions).foregroundStyle(
                    palette.mutedText)
                if authenticator {
                    ActionButton(
                        Strings.checkStatus, variant: .link,
                        action: authentication.checkPasskey)
                }
            }
        case .newPassword:
            PasswordExplanation(isNewAccount: true)
            newPasswordFields
        case .retrySave:
            Text(Strings.retrySavingDescription)
        }
    }

    private var newPasswordFields: some View {
        NewPasswordFields(
            password: Binding(
                get: { authentication.state.password }, set: { authentication.updatePassword($0) }),
            confirmation: Binding(
                get: { authentication.state.confirmation },
                set: { authentication.updateConfirmation($0) }),
            requirement: authentication.state.passwordTooShort
                ? Strings.minimumPasswordLength(Authentication.minimumPasswordLength) : nil,
            strength: nil, onSubmit: authentication.submit)
    }

    private var code: Binding<String> {
        Binding(get: { authentication.state.code }, set: { authentication.updateCode($0) })
    }

    // Museum accepts a resend within 25 seconds without sending another code.
    private func countDownToResend() async {
        let end = Date.now.addingTimeInterval(30)
        repeat {
            resendInSeconds = max(0, Int(end.timeIntervalSinceNow.rounded(.up)))
            try? await Task.sleep(for: .seconds(1))
        } while resendInSeconds > 0 && !Task.isCancelled
    }

    private var title: String {
        switch authentication.state.step {
        case .resume: authentication.mode == .login ? Strings.logInAgain : Strings.resumeSignup
        case .email:
            authentication.mode == .login ? Strings.loginToEnte : Strings.createAccountTitle
        case .password: Strings.logInLabel
        case .emailCode: Strings.verifyEmail
        case .secondFactor: Strings.twoFactorAuthTitle
        case .newPassword: Strings.createPassword
        case .retrySave: Strings.saveAccount
        }
    }

    private var actionTitle: String {
        switch authentication.state.step {
        case .retrySave: Strings.retrySaving
        case .resume: Strings.retry
        case .password: Strings.logInLabel
        case .emailCode: Strings.verify
        case .secondFactor(let authenticator, _):
            authenticator ? Strings.verify : Strings.checkStatus
        case .newPassword: Strings.createAccount
        default: Strings.continueLabel
        }
    }
}
