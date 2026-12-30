import SwiftUI

public enum ActionVariant: Sendable {
    case primary
    case secondary
    case neutral
    case critical
    case criticalText
    case link
}

public enum ActionDensity: Sendable {
    case regular
    case compact
}

public enum ActionSize: Sendable {
    case small
    case large
}

public struct ActionButton: View {
    @Environment(\.isEnabled) private var enabled
    private let title: String
    private let variant: ActionVariant
    private let size: ActionSize
    private let density: ActionDensity
    private let loading: Bool
    private let action: () -> Void

    public init(
        _ title: String,
        variant: ActionVariant = .primary,
        size: ActionSize = .large,
        density: ActionDensity = .regular,
        loading: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.variant = variant
        self.size = size
        self.density = density
        self.loading = loading
        self.action = action
    }

    public var body: some View {
        let inlineLink = variant == .link && size == .small
        Button(action: action) {
            Text(title)
                .lineLimit(2)
                .font(density == .regular ? EnteTypography.bodyBold : EnteTypography.body)
                .opacity(loading ? 0 : 1)
                .overlay {
                    if loading {
                        ActionProgress()
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: size == .large ? .infinity : nil, minHeight: inlineLink ? nil : 24)
                .padding(.horizontal, inlineLink ? 0 : EnteSpacing.xl)
                .padding(.vertical, inlineLink ? 4 : density == .regular ? 16 : 12)
        }
        .buttonStyle(
            ActionStyle(variant: variant, enabled: enabled, loading: loading)
        )
        .disabled(loading)
        .accessibilityLabel(title)
    }
}

private struct ActionStyle: ButtonStyle {
    @Environment(\.entePalette) private var palette
    let variant: ActionVariant
    let enabled: Bool
    let loading: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? foreground : palette.disabledText)
            .modifier(
                ActionSurface(
                    color: enabled || background == nil ? background : palette.fill,
                    glass: enabled, interactive: enabled && !loading,
                    tinted: variant != .secondary)
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: EnteMotion.quick), value: configuration.isPressed)
    }

    private var background: Color? {
        switch variant {
        case .primary: palette.primary
        case .secondary: palette.fillDarker
        case .neutral: palette.text
        case .critical: palette.danger
        case .criticalText, .link: nil
        }
    }

    private var foreground: Color {
        switch variant {
        case .primary: palette.onPrimary
        case .secondary: palette.text
        case .neutral: palette.reverseText
        case .critical: palette.reverseText
        case .criticalText: palette.danger
        case .link: palette.primary
        }
    }
}

private struct ActionSurface: ViewModifier {
    let color: Color?
    let glass: Bool
    let interactive: Bool
    let tinted: Bool

    func body(content: Content) -> some View {
        if let color {
            if #available(iOS 26, tvOS 26, *), glass {
                content
                    .glassEffect(
                        .regular.tint(tinted ? color : nil).interactive(interactive),
                        in: .capsule
                    )
                    .contentShape(Capsule())
            } else {
                content
                    .background(color, in: Capsule())
                    .contentShape(Capsule())
            }
        } else {
            content.contentShape(Rectangle())
        }
    }
}

private struct ActionProgress: View {
    @State private var rotating = false

    var body: some View {
        Circle()
            .trim(from: 0.15, to: 0.85)
            .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 20, height: 20)
            .rotationEffect(.degrees(rotating ? 360 : 0))
            .animation(.linear(duration: 0.8).repeatForever(autoreverses: false), value: rotating)
            .onAppear { rotating = true }
    }
}
