import EnteComponents
import SwiftUI

public struct PasswordExplanation: View {
    @Environment(\.entePalette) private var palette
    private let isNewAccount: Bool

    public init(isNewAccount: Bool) {
        self.isNewAccount = isNewAccount
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: EnteSpacing.sm) {
            Text(isNewAccount ? Strings.enterPasswordToEncrypt : Strings.enterNewPasswordToEncrypt)
            Text(Strings.passwordWarning)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(EnteTypography.body)
        .lineSpacing(3)
        .foregroundStyle(palette.mutedText)
    }
}
