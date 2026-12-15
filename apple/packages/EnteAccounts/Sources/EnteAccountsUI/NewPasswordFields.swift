import EnteComponents
import SwiftUI

public struct NewPasswordFields: View {
    @Environment(\.entePalette) private var palette
    @Binding private var password: String
    @Binding private var confirmation: String
    private let strength: PasswordStrength?
    private let onSubmit: () -> Void
    @FocusState private var confirmationFocused: Bool
    @State private var showStrength = false
    @State private var showMatch = false

    public init(
        password: Binding<String>, confirmation: Binding<String>, strength: PasswordStrength?,
        onSubmit: @escaping () -> Void
    ) {
        _password = password
        _confirmation = confirmation
        self.strength = strength
        self.onSubmit = onSubmit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: EnteSpacing.sm) {
                PasswordField(
                    Strings.password, text: $password, required: true,
                    placeholder: Strings.password,
                    state: showStrength && strength == .strong ? .success : .normal,
                    contentType: .newPassword, returnKeyType: .next,
                    onSubmit: { confirmationFocused = true })
                if showStrength, let strength {
                    Text(strength.message)
                        .font(EnteTypography.mini)
                        .foregroundStyle(strength == .strong ? palette.primary : palette.caution)
                }
            }
            PasswordField(
                Strings.confirmPassword, text: $confirmation, required: true,
                placeholder: Strings.confirmPassword,
                message: confirmationMessage,
                state: confirmationMessage == nil
                    ? .normal : password == confirmation ? .success : .error,
                contentType: .newPassword, onSubmit: onSubmit
            )
            .focused($confirmationFocused)
        }
        .task(id: password) {
            showStrength = false
            guard !password.isEmpty else { return }
            do {
                try await Task.sleep(for: .seconds(1))
                showStrength = true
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

    private var confirmationMessage: String? {
        guard showMatch, !password.isEmpty else { return nil }
        return password == confirmation ? Strings.passwordsMatch : Strings.passwordsDontMatch
    }
}
