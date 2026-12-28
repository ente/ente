import EnteComponents
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// The shared RecoveryKeyView writes in white on the primary color, which is cream in Space.
struct ProtectedRecoveryKey: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.entePalette) private var palette
    let words: String
    @State private var sharing = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: EnteSpacing.xl) {
            Text(Strings.recoveryKeyOnForgotPassword)
            Text(verbatim: words)
                .font(.system(.body, design: .monospaced))
                .lineSpacing(EnteSpacing.xs)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EnteSpacing.xl)
                .foregroundStyle(palette.text)
                .background(
                    palette.fill,
                    in: RoundedRectangle(cornerRadius: EnteRadius.extraLarge, style: .continuous))
            HStack(spacing: EnteSpacing.sm) {
                ActionButton(copied ? Strings.keyCopied : Strings.copyKey, variant: .secondary) {
                    UIPasteboard.general.setItems(
                        [[UTType.plainText.identifier: words]],
                        options: [
                            .localOnly: true, .expirationDate: Date().addingTimeInterval(60),
                        ])
                    copied = true
                }
                ActionButton(Strings.saveKey, variant: .secondary) { sharing = true }
            }
            Text(Strings.recoveryKeySaveDescription)
        }
        .foregroundStyle(palette.mutedText)
        .sheet(isPresented: $sharing) { ShareKey(words: words) }
        .privacySensitive()
        .opacity(phase == .active ? 1 : 0)
    }
}

private struct ShareKey: UIViewControllerRepresentable {
    let words: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [words], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
