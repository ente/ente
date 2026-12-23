import SwiftUI

public struct TileLabel: View {
    @Environment(\.entePalette) private var palette
    private let title: String
    private let subtitle: String?
    private let symbol: String
    private let color: Color

    public init(_ title: String, subtitle: String? = nil, symbol: String, color: Color) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.color = color
    }

    public var body: some View {
        HStack(spacing: EnteSpacing.md) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(
                    color.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(palette.text)
                if let subtitle {
                    Text(subtitle).font(EnteTypography.mini).foregroundStyle(palette.mutedText)
                }
            }
        }
        .frame(minHeight: 40)
        .accessibilityElement(children: .combine)
    }
}
