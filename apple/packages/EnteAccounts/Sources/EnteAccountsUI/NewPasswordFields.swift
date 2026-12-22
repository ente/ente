import EnteComponents
import SwiftUI

public struct NewPasswordFields: View {
    @Environment(\.entePalette) private var palette
    @Binding private var password: String
    @Binding private var confirmation: String
    private let minimumLength: Int
    private let strength: PasswordStrength?
    private let onSubmit: () -> Void
    @FocusState private var confirmationFocused: Bool
    @State private var showFeedback = false
    @State private var showMatch = false

    public init(
        password: Binding<String>, confirmation: Binding<String>, minimumLength: Int,
        strength: PasswordStrength?, onSubmit: @escaping () -> Void
    ) {
        _password = password
        _confirmation = confirmation
        self.minimumLength = minimumLength
        self.strength = strength
        self.onSubmit = onSubmit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: EnteSpacing.md) {
            VStack(alignment: .leading, spacing: EnteSpacing.sm) {
                PasswordField(
                    text: $password, placeholder: Strings.password,
                    message: tooShort ? Strings.minimumPasswordLength(minimumLength) : nil,
                    state: passwordState, contentType: .newPassword, returnKeyType: .next,
                    onSubmit: { confirmationFocused = true })
                if showFeedback, !tooShort, let strength {
                    Text(strength.message)
                        .font(EnteTypography.mini)
                        .foregroundStyle(strength == .strong ? palette.primary : palette.caution)
                }
            }
            PasswordField(
                text: $confirmation, placeholder: Strings.confirmPassword,
                message: confirmationMessage,
                state: confirmationMessage == nil
                    ? .normal : password == confirmation ? .success : .error,
                contentType: .newPassword, onSubmit: onSubmit
            )
            .focused($confirmationFocused)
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

    private var tooShort: Bool { password.unicodeScalars.count < minimumLength }

    private var passwordState: InputState {
        guard showFeedback else { return .normal }
        return tooShort ? .error : strength == .strong ? .success : .normal
    }

    private var confirmationMessage: String? {
        guard showMatch, !tooShort else { return nil }
        return password == confirmation ? Strings.passwordsMatch : Strings.passwordsDontMatch
    }
}
