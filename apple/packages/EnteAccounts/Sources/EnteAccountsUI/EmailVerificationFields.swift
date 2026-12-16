import EnteComponents
import SwiftUI

public struct EmailVerificationFields: View {
    @Environment(\.entePalette) private var palette
    @Binding private var code: String
    private let email: String
    private let error: String?
    private let resendInSeconds: Int
    private let onResend: () -> Void

    public init(
        email: String, code: Binding<String>, error: String? = nil,
        resendInSeconds: Int = 0, onResend: @escaping () -> Void
    ) {
        self.email = email
        _code = code
        self.error = error
        self.resendInSeconds = resendInSeconds
        self.onResend = onResend
    }

    public var body: some View {
        VStack(spacing: EnteSpacing.sm) {
            Text(Strings.weHaveSentCode(email: email))
                .foregroundStyle(palette.text)
            Text(Strings.checkInboxAndSpamFolder)
                .foregroundStyle(palette.mutedText)
            VerificationCodeField(Strings.verificationCode, code: $code, error: error)
                .padding(.top, 24)
            ActionButton(
                resendInSeconds > 0
                    ? Strings.resendCodeInSeconds(seconds: resendInSeconds) : Strings.resendCode,
                variant: .link, size: .small, action: onResend
            )
            .disabled(resendInSeconds > 0)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .multilineTextAlignment(.center)
        .font(EnteTypography.body)
    }
}
