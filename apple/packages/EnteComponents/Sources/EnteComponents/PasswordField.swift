import SwiftUI
import UIKit

public struct PasswordField: View {
    @Binding private var text: String
    @State private var focus = PasswordFocus.idle
    @State private var isRevealed = false
    @Environment(\.entePalette) private var palette
    @Environment(\.isEnabled) private var enabled
    private let label: String?
    private let required: Bool
    private let placeholder: String
    private let message: String?
    private let state: InputState
    private let contentType: UITextContentType
    private let returnKeyType: UIReturnKeyType
    private let autofocus: Bool
    private let focusTrigger: Int
    private let onSubmit: () -> Void

    public init(
        _ label: String? = nil,
        text: Binding<String>,
        required: Bool = false,
        placeholder: String = "",
        message: String? = nil,
        state: InputState = .normal,
        contentType: UITextContentType = .password,
        returnKeyType: UIReturnKeyType = .done,
        autofocus: Bool = false,
        focusTrigger: Int = 0,
        onSubmit: @escaping () -> Void = {}
    ) {
        self.label = label
        self.required = required
        _text = text
        self.placeholder = placeholder
        self.message = message
        self.state = state
        self.contentType = contentType
        self.returnKeyType = returnKeyType
        self.autofocus = autofocus
        self.focusTrigger = focusTrigger
        self.onSubmit = onSubmit
    }

    public var body: some View {
        InputFrame(
            label: label, required: required, message: message, state: state,
            focused: focus == .editing,
            focus: { if enabled && focus == .idle { focus = .requested } }
        ) {
            PasswordEditor(
                text: $text, focus: $focus, isRevealed: isRevealed,
                label: label ?? placeholder, placeholder: placeholder, enabled: enabled,
                textColor: UIColor(enabled ? palette.text : palette.disabledText),
                hintColor: UIColor(enabled ? palette.hintText : palette.disabledText),
                tintColor: UIColor(palette.primary), contentType: contentType,
                returnKeyType: returnKeyType, onSubmit: onSubmit
            )
            .privacySensitive()
        } trailing: {
            IconAction(action: { isRevealed.toggle() }) {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
            }
            .accessibilityLabel(isRevealed ? Strings.hidePassword : Strings.showPassword)
            .padding(.trailing, -EnteSpacing.md)
        }
        .task(id: enabled) {
            if !enabled { focus = .idle } else if autofocus { focus = .requested }
        }
        .task(id: focusTrigger) {
            if focusTrigger > 0 && enabled && focus == .idle { focus = .requested }
        }
    }
}

private enum PasswordFocus {
    case idle, requested, editing
}

private struct PasswordEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var focus: PasswordFocus
    let isRevealed: Bool
    let label: String
    let placeholder: String
    let enabled: Bool
    let textColor: UIColor
    let hintColor: UIColor
    let tintColor: UIColor
    let contentType: UITextContentType
    let returnKeyType: UIReturnKeyType
    let onSubmit: () -> Void

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.addTarget(
            context.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = textColor
        field.tintColor = tintColor
        field.attributedPlaceholder = NSAttributedString(
            string: placeholder, attributes: [.foregroundColor: hintColor])
        field.accessibilityLabel = label
        field.isEnabled = enabled
        field.textContentType = contentType
        field.returnKeyType = returnKeyType
        if field.text != text { field.text = text }
        if field.isSecureTextEntry == isRevealed {
            let selection = field.selectedTextRange
            field.isSecureTextEntry = !isRevealed
            if field.isFirstResponder {
                field.text = ""
                field.insertText(text)
                field.selectedTextRange = selection
            }
        }
        if focus == .requested && enabled && !field.isFirstResponder {
            field.becomeFirstResponder()
        }
        if !enabled && field.isFirstResponder { field.resignFirstResponder() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context)
        -> CGSize?
    {
        CGSize(
            width: proposal.width ?? uiView.intrinsicContentSize.width,
            height: uiView.intrinsicContentSize.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: PasswordEditor
        init(_ parent: PasswordEditor) { self.parent = parent }

        @objc func changed(_ field: UITextField) {
            let value = field.text ?? ""
            if parent.text != value { parent.text = value }
        }
        func textFieldDidBeginEditing(_ field: UITextField) {
            syncFocus(of: field)
        }
        func textFieldDidEndEditing(_ field: UITextField) {
            changed(field)
            syncFocus(of: field)
        }
        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            changed(field)
            parent.onSubmit()
            return true
        }

        private func syncFocus(of field: UITextField) {
            Task { @MainActor [weak self, weak field] in
                guard let self, let field else { return }
                let actual: PasswordFocus = field.isFirstResponder ? .editing : .idle
                if self.parent.focus != actual { self.parent.focus = actual }
            }
        }
    }
}
