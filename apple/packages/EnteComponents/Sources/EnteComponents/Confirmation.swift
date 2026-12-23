import SwiftUI

public extension View {
    func confirmation(
        _ title: String,
        isPresented: Binding<Bool>,
        message: String? = nil,
        action: String,
        role: ButtonRole? = .destructive,
        perform: @escaping () -> Void
    ) -> some View {
        confirmationDialog(title, isPresented: isPresented, titleVisibility: .visible) {
            Button(action, role: role, action: perform)
        } message: {
            if let message { Text(message) }
        }
    }
}
