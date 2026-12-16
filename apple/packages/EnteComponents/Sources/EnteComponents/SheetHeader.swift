import SwiftUI

public struct SheetHeader<Leading: View, Trailing: View>: View {
    @Environment(\.entePalette) private var palette
    private let title: String
    private let leading: Leading
    private let trailing: Trailing

    public init(
        _ title: String,
        @ViewBuilder leading: () -> Leading = { EmptyView() },
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.leading = leading()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: EnteSpacing.md) {
            leading
            Text(title)
                .font(EnteTypography.heading2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            trailing
        }
        .foregroundStyle(palette.text)
    }
}
