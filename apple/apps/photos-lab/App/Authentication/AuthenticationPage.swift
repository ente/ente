import EnteAccountsUI
import EnteComponents
import SwiftUI
import UIKit

struct AuthenticationPage: View {
    @ObservedObject var authentication: Authentication
    @Environment(\.entePalette) private var palette
    @State private var confirmingSavedKey = false
    @State private var keyboardVisible = false
    let onClose: () -> Void

    var body: some View {
        let state = authentication.state
        let showsModePrompt =
            authentication.allowsSignup && state.step == .email && !keyboardVisible
        AccountPage(
            title: title, onClose: onClose,
            actionsBottomPadding: showsModePrompt ? EnteSpacing.sm : EnteSpacing.lg
        ) {
            fields.disabled(!state.editable)
            if let error = state.error {
                Text(error.message).foregroundStyle(palette.danger)
                    .accessibilityIdentifier("authentication.error")
            }
            if state.codeSent {
                Text(Strings.codeResent).foregroundStyle(palette.mutedText)
            }
        } actions: {
            if state.step == .complete {
                ActionButton(Strings.done, action: onClose)
            } else if state.error == .restartRequired {
                ActionButton(
                    state.mode == .signup ? Strings.goBack : Strings.startAgain, action: onClose)
            } else {
                ActionButton(actionTitle, loading: state.busy, action: submit)
                    .disabled(!(authentication.canSubmit || savingKey) || !state.editable)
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
                .frame(minHeight: 28)
                .padding(.top, EnteSpacing.sm)
                .frame(maxWidth: .infinity)
            }
        }
        .disabled(state.step == .retired)
        .onReceive(
            NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)
        ) { _ in keyboardVisible = true }
        .onReceive(
            NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
        ) { _ in keyboardVisible = false }
        .confirmationDialog(
            Strings.savedRecoveryKeyQuestion, isPresented: $confirmingSavedKey,
            titleVisibility: .visible
        ) {
            Button(Strings.confirmSavedRecoveryKey) {
                authentication.acknowledgeRecoveryKey(true)
                authentication.submit()
            }
        } message: {
            Text(Strings.recoveryKeyOnForgotPassword)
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
                label: Strings.email, required: true,
                placeholder: authentication.mode == .signup ? Strings.email : Strings.emailHint
            )
            .textContentType(.username).keyboardType(.emailAddress)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .submitLabel(.go)
            .onSubmit(submit)
            if authentication.mode == .signup {
                SignupConsent(
                    agreed: Binding(
                        get: { authentication.state.agreedToTerms },
                        set: { authentication.agreeToTerms($0) }))
            }
        case .password:
            VStack(alignment: .trailing, spacing: EnteSpacing.md) {
                PasswordField(
                    Strings.password,
                    text: Binding(
                        get: { authentication.state.password },
                        set: { authentication.updatePassword($0) }),
                    required: true, placeholder: Strings.enterYourPasswordHint, onSubmit: submit)
            }
        case .emailCode:
            EmailVerificationFields(
                email: state.email, code: code, onResend: authentication.resendCode
            )
            .onSubmit(submit)
        case .secondFactor(let authenticator, let url):
            if authenticator {
                Text(Strings.enterCodeHint)
                VerificationCodeField(Strings.verificationCode, code: code).onSubmit(submit)
            }
            if let url {
                Link(Strings.verifyWithPasskey, destination: url)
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
            Text(Strings.minimumPasswordLength(Authentication.minimumPasswordLength))
            newPasswordFields
        case .retrySave:
            Text(Strings.retrySavingDescription)
        case .saveRecoveryKey(let words):
            ProtectedRecoveryKey(words: words)
        case .complete:
            Text(Strings.allSet).font(EnteTypography.heading2).accessibilityAddTraits(.isHeader)
        case .retired:
            EmptyView()
        }
    }

    private var newPasswordFields: some View {
        NewPasswordFields(
            password: Binding(
                get: { authentication.state.password }, set: { authentication.updatePassword($0) }),
            confirmation: Binding(
                get: { authentication.state.confirmation },
                set: { authentication.updateConfirmation($0) }),
            strength: nil, onSubmit: submit)
    }

    private var savingKey: Bool {
        if case .saveRecoveryKey = authentication.state.step { return true }
        return false
    }

    private var code: Binding<String> {
        Binding(get: { authentication.state.code }, set: { authentication.updateCode($0) })
    }

    private func submit() {
        if savingKey {
            confirmingSavedKey = true
        } else {
            authentication.submit()
        }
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
        case .saveRecoveryKey: Strings.recoveryKey
        case .retrySave: Strings.saveAccount
        case .complete: Strings.accountReady
        case .retired: Strings.account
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
        case .saveRecoveryKey: Strings.createAccount
        default: Strings.continueLabel
        }
    }
}
