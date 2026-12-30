import EnteComponents
import SwiftUI

public struct NewPasswordFields: View {
    @Environment(\.entePalette) private var palette
    @Binding private var password: String
    @Binding private var confirmation: String
    private let requirement: String?
    private let strength: PasswordStrength?
    private let onSubmit: () -> Void
    @State private var confirmationFocusRequest = 0
    @State private var showFeedback = false
    @State private var showMatch = false

    public init(
        password: Binding<String>, confirmation: Binding<String>, requirement: String?,
        strength: PasswordStrength?, onSubmit: @escaping () -> Void
    ) {
        _password = password
        _confirmation = confirmation
        self.requirement = requirement
        self.strength = strength
        self.onSubmit = onSubmit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: EnteSpacing.md) {
            VStack(alignment: .leading, spacing: EnteSpacing.sm) {
                PasswordField(
                    text: $password, placeholder: Strings.password,
                    message: requirement,
                    state: passwordState, contentType: .newPassword, returnKeyType: .next,
                    onSubmit: { confirmationFocusRequest += 1 })
                if showFeedback, requirement == nil, let strength {
                    Text(strength.message)
                        .font(EnteTypography.mini)
                        .foregroundStyle(strength == .strong ? palette.primary : palette.caution)
                }
            }
            PasswordField(
                text: $confirmation, placeholder: Strings.confirmPassword,
                message: confirmationMessage,
                state: confirmationMessage == nil
                    ? .normal
                    : password.utf8.elementsEqual(confirmation.utf8) ? .success : .error,
                contentType: .newPassword, focusTrigger: confirmationFocusRequest,
                onSubmit: onSubmit
            )
        }
        .task(id: password) {
            showFeedback = false
            guard !password.isEmpty else { return }
            do {
                try await Task.sleep(for: .seconds(1))
                showFeedback = true
            } catch {}
        }
        .task(id: confirmation) {
            showMatch = false
            guard !confirmation.isEmpty else { return }
            do {
                try await Task.sleep(for: .seconds(1))
                showMatch = true
            } catch {}
        }
    }

    private var passwordState: InputState {
        guard showFeedback else { return .normal }
        return requirement != nil ? .error : strength == .strong ? .success : .normal
    }

    private var confirmationMessage: String? {
        guard showMatch, requirement == nil else { return nil }
        return password.utf8.elementsEqual(confirmation.utf8)
            ? Strings.passwordsMatch : Strings.passwordsDontMatch
    }
}
