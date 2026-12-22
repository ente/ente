import SwiftUI

public struct VerificationCodeField: View {
    @Binding private var code: String
    @State private var input: String
    @FocusState private var focused: Bool
    @Environment(\.entePalette) private var palette
    @Environment(\.isEnabled) private var enabled
    private let label: String
    private let error: String?

    public init(_ label: String, code: Binding<String>, error: String? = nil) {
        self.label = label
        _code = code
        _input = State(initialValue: code.wrappedValue)
        self.error = error
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: EnteSpacing.sm) {
            TextField("", text: $input)
                .onChange(of: input) { value in
                    let digits = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                    input = digits
                    code = digits
                }
                .onChange(of: code) { input = $0 }
                .textFieldStyle(.plain)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .autocorrectionDisabled()
                .focused($focused)
                .foregroundStyle(.clear)
                .tint(.clear)
                .font(.title2.bold())
                .frame(minHeight: 60)
                .accessibilityLabel(label)
                .accessibilityHint(error ?? "")
                .privacySensitive()
                .overlay {
                    HStack(spacing: EnteSpacing.sm) {
                        let digits = Array(code)
                        ForEach(0..<6) { index in
                            let filled = index < digits.count
                            let active = focused && index == min(code.count, 5)
                            Text(index < digits.count ? String(digits[index]) : " ")
                                .font(.system(.title2, design: .rounded, weight: .bold))
                                .foregroundStyle(
                                    !enabled
                                        ? palette.mutedText
                                        : error != nil ? palette.danger : palette.primary
                                )
                                .frame(maxWidth: .infinity, minHeight: 60)
                                .background(
                                    !enabled
                                        ? palette.fill
                                        : filled && error == nil
                                            ? palette.primarySurface : palette.surface,
                                    in: RoundedRectangle(cornerRadius: EnteRadius.large)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: EnteRadius.large)
                                        .strokeBorder(
                                            error == nil ? palette.primary : palette.danger,
                                            lineWidth: enabled && (error != nil || active) ? 2 : 0)
                                }
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .animation(.easeOut(duration: EnteMotion.quick), value: code)
                .animation(.easeOut(duration: EnteMotion.quick), value: focused)
                .task(id: enabled) { focused = enabled }
            if let error {
                Text(error).font(EnteTypography.mini).foregroundStyle(palette.danger)
            }
        }
    }
}
