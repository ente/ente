import EnteAccountsUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct RecoveryKeyScreen: View {
    let words: String
    let onClose: () -> Void

    var body: some View {
        AccountPage(title: Strings.recoveryKey, onClose: onClose) {
            ProtectedRecoveryKey(words: words)
        } actions: {
        }
    }
}

struct ProtectedRecoveryKey: View {
    @Environment(\.scenePhase) private var phase
    let words: String
    @State private var sharing = false

    var body: some View {
        RecoveryKeyView(
            words: words,
            onCopy: {
                UIPasteboard.general.setItems(
                    [[UTType.plainText.identifier: words]],
                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
            }, onSave: { sharing = true }
        )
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
