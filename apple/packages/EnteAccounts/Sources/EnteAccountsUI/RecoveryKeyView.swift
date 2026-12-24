import EnteComponents
import SwiftUI

public struct RecoveryKeyView: View {
    @Environment(\.entePalette) private var palette
    @State private var copied = false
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
            Text(verbatim: words)
                .font(.system(.body, design: .monospaced))
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EnteSpacing.xl)
                .foregroundStyle(.white)
                .background(
                    LinearGradient(
                        colors: [palette.primaryDark, palette.primaryDarker],
                        startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: EnteRadius.extraLarge, style: .continuous)
                )
                .privacySensitive()
            HStack(spacing: EnteSpacing.sm) {
                ActionButton(copied ? Strings.keyCopied : Strings.copyKey, variant: .secondary) {
                    onCopy()
                    copied = true
                }
                ActionButton(Strings.saveKey, variant: .secondary, action: onSave)
            }
            Text(Strings.recoveryKeySaveDescription)
        }
        .font(EnteTypography.body)
        .foregroundStyle(palette.mutedText)
    }
}
