import EnteComponents
import SwiftUI

public struct RecoveryKeyView: View {
    @Environment(\.entePalette) private var palette
    private let words: String
    private let onCopy: () -> Void
    private let onSave: () -> Void

    public init(words: String, onCopy: @escaping () -> Void, onSave: @escaping () -> Void) {
        self.words = words
        self.onCopy = onCopy
        self.onSave = onSave
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: EnteSpacing.xl) {
            Text(Strings.recoveryKeyOnForgotPassword)
            Button(action: onCopy) {
                HStack(alignment: .top, spacing: EnteSpacing.lg) {
                    Text(verbatim: words)
                        .font(.system(.callout, design: .monospaced))
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "doc.on.doc")
                        .font(.title3)
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                }
                .padding(EnteSpacing.xl)
                .foregroundStyle(.white)
                .background(
                    palette.primaryDark, in: RoundedRectangle(cornerRadius: EnteRadius.large))
            }
            .buttonStyle(.plain)
            .privacySensitive()
            .accessibilityHint(Strings.copyRecoveryKey)
            Text(Strings.recoveryKeySaveDescription)
            ActionButton(Strings.saveKey, action: onSave)
        }
        .font(EnteTypography.body)
        .lineSpacing(3)
        .foregroundStyle(palette.mutedText)
    }
}
