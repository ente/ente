import SwiftUI
import UIKit

let quickReactionList = ["❤️", "😂", "😮", "😢", "🙏", "👍"]

private func reactionBase(_ emoji: String) -> String {
    String(
        emoji.unicodeScalars.filter { scalar in
            scalar.value != 0xFE0F && !(0x1F3FB...0x1F3FF).contains(scalar.value)
        })
}

func quickReactions(ownEmoji: String?) -> [String] {
    guard let ownEmoji, !quickReactionList.contains(ownEmoji) else { return quickReactionList }
    let base = reactionBase(ownEmoji)
    if let index = quickReactionList.firstIndex(where: { reactionBase($0) == base }) {
        var choices = quickReactionList
        choices[index] = ownEmoji
        return choices
    }
    return Array(quickReactionList.dropLast()) + [ownEmoji]
}

struct ReactionMenuContent: View {
    let ownEmoji: String?
    let onReact: (String) -> Void
    let onMore: () -> Void

    var body: some View {
        let choices = quickReactions(ownEmoji: ownEmoji)
        ControlGroup {
            ForEach(Array(choices.prefix(3)), id: \.self) { emoji in
                reactionButton(emoji)
            }
        }
        ControlGroup {
            ForEach(Array(choices.dropFirst(3)), id: \.self) { emoji in
                reactionButton(emoji)
            }
        }
        Button(Strings.moreReactions, systemImage: "plus", action: onMore)
    }

    private func reactionButton(_ emoji: String) -> some View {
        let isSelected = emoji == ownEmoji
        return Button {
            Haptics.tap()
            withAnimation(.pop) { onReact(emoji) }
        } label: {
            Text(isSelected ? "\(emoji) ✓" : emoji)
        }
        .accessibilityLabel(isSelected ? Strings.removeReaction(emoji) : Strings.reactWith(emoji))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct ChatReactionBadge: View {
    let reaction: String

    var body: some View {
        Group {
            if reaction == "❤️" {
                Image(systemName: "heart.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Ink.ember)
            } else {
                Text(reaction)
                    .font(.system(size: 14))
            }
        }
        .padding(.horizontal, 6)
        .frame(minWidth: 28, minHeight: 24)
        .background(Ink.raised, in: Capsule())
        .overlay { Capsule().strokeBorder(Ink.canvas, lineWidth: 2) }
        .accessibilityLabel(reaction == "❤️" ? Strings.like : Strings.reactedWith(reaction))
    }
}

struct EmojiPickerSheet: View {
    let currentEmoji: String?
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var rejected = false

    var body: some View {
        ZStack {
            HStack(spacing: Gap.md) {
                ZStack {
                    Circle()
                        .fill(Ink.lifted)
                        .overlay { Circle().strokeBorder(Ink.line, lineWidth: 1) }
                    if let currentEmoji {
                        Text(currentEmoji).font(.title3)
                    } else {
                        Image(systemName: "face.smiling")
                            .font(.body)
                            .foregroundStyle(Ink.faint)
                    }
                }
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)

                Text(rejected ? Strings.pickAnEmoji : Strings.chooseEmoji)
                    .font(.spaceProse)
                    .foregroundStyle(rejected ? Ink.ember : Ink.dust)
                Spacer(minLength: 0)
            }
            .allowsHitTesting(false)

            EmojiInputField(
                onPick: { emoji in
                    Haptics.tap()
                    onPick(emoji)
                    dismiss()
                },
                onInvalid: { rejected = true }
            )
            .frame(maxWidth: .infinity, minHeight: 48)
        }
        .padding(.horizontal, SpaceMetrics.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Ink.raised.ignoresSafeArea())
        .presentationBackground(Ink.raised)
        .presentationDetents([.height(88)])
        .presentationDragIndicator(.visible)
    }
}

private struct EmojiInputField: UIViewRepresentable {
    let onPick: (String) -> Void
    let onInvalid: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onInvalid: onInvalid)
    }

    func makeUIView(context: Context) -> EmojiTextField {
        let field = EmojiTextField()
        field.delegate = context.coordinator
        field.keyboardAppearance = .dark
        field.backgroundColor = .clear
        field.textColor = .clear
        field.tintColor = .clear
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.returnKeyType = .done
        field.accessibilityLabel = Strings.chooseEmoji
        field.addTarget(
            context.coordinator, action: #selector(Coordinator.textChanged(_:)),
            for: .editingChanged)
        return field
    }

    func updateUIView(_ uiView: EmojiTextField, context: Context) {
        context.coordinator.onPick = onPick
        context.coordinator.onInvalid = onInvalid
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var onPick: (String) -> Void
        var onInvalid: () -> Void
        private var didPick = false

        init(onPick: @escaping (String) -> Void, onInvalid: @escaping () -> Void) {
            self.onPick = onPick
            self.onInvalid = onInvalid
        }

        @objc func textChanged(_ textField: UITextField) {
            guard textField.markedTextRange == nil else { return }
            let trimmed = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !didPick else { return }
            if trimmed.count == 1 && isValidEmoji(emoji: trimmed) {
                didPick = true
                textField.text = ""
                textField.resignFirstResponder()
                onPick(trimmed)
            } else {
                textField.text = ""
                onInvalid()
            }
        }
    }
}

private final class EmojiTextField: UITextField {
    private var autoFocus = true

    override var textInputContextIdentifier: String? { "" }

    override var textInputMode: UITextInputMode? {
        UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" }
            ?? super.textInputMode
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, autoFocus else { return }
        autoFocus = false
        DispatchQueue.main.async { [weak self] in
            self?.becomeFirstResponder()
        }
    }
}
