import EnteComponents
import SwiftUI

public struct SignupConsent: View {
    @Environment(\.entePalette) private var palette
    @Environment(\.isEnabled) private var enabled
    @Binding private var agreed: Bool
    private let message: AttributedString

    public init(agreed: Binding<Bool>) {
        guard let terms = URL(string: "https://ente.com/terms"),
            let privacy = URL(string: "https://ente.com/privacy")
        else { preconditionFailure("Invalid Ente signup links") }
        self.init(agreed: agreed, termsURL: terms, privacyURL: privacy)
    }

    public init(agreed: Binding<Bool>, termsURL: URL, privacyURL: URL) {
        _agreed = agreed
        message = Strings.signUpTerms(terms: termsURL, privacy: privacyURL)
    }

    public var body: some View {
        HStack(spacing: 0) {
            Checkmark(isOn: $agreed, accessibilityLabel: String(message.characters))
                .padding(.leading, -10)
            Text(enabled ? message : AttributedString(message.characters))
                .font(EnteTypography.body)
                .foregroundStyle(enabled ? palette.mutedText : palette.disabledText)
                .tint(palette.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
