import EnteAccounts
import EnteComponents
import SwiftUI

struct UnfinishedSignup: View {
    @Environment(\.entePalette) private var palette
    let runtime: SpaceRuntime
    let pending: PendingSignup
    @State private var discard = false

    var body: some View {
        AccountPage(title: Strings.finishSignup, leading: .close(runtime.closePage)) {
            Text(pending.email).foregroundStyle(palette.mutedText)
        } actions: {
            ActionButton(Strings.resumeSignup) { runtime.resumeSignup(pending) }
            ActionButton(Strings.discardSignup, variant: .criticalText) { discard = true }
                .confirmation(
                    Strings.discardSignupFor(pending.email), isPresented: $discard,
                    message: Strings.discardSignupDescription, action: Strings.discardSignup
                ) { Task { await runtime.discardSignup(pending) } }
        }
    }
}
