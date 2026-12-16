import EnteComponents
import SwiftUI

public struct SignOutOtherDevicesPrompt: View {
    private let onKeepSignedIn: () -> Void
    private let onSignOut: () -> Void
    private let onDismiss: () -> Void

    public init(
        onKeepSignedIn: @escaping () -> Void,
        onSignOut: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.onKeepSignedIn = onKeepSignedIn
        self.onSignOut = onSignOut
        self.onDismiss = onDismiss
    }

    public var body: some View {
        SheetContent(
            title: Strings.signOutFromOtherDevices, message: Strings.signOutOtherBody,
            dismiss: onDismiss
        ) {
            VStack(spacing: EnteSpacing.sm) {
                ActionButton(Strings.doNotSignOut, action: onKeepSignedIn)
                ActionButton(Strings.signOutOtherDevices, variant: .criticalText, action: onSignOut)
            }
        }
        .lineSpacing(3)
    }
}
