import SwiftUI

public struct FormPage<Header: View, Content: View, Actions: View>: View {
    @Environment(\.entePalette) private var palette
    private let title: String
    private let header: Header?
    private let content: Content
    private let actions: Actions

    public init(
        _ title: String,
        header: Header?,
        @ViewBuilder content: () -> Content,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.header = header
        self.content = content()
        self.actions = actions()
    }

    public var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: EnteSpacing.xl) {
                    header.padding(.horizontal, -EnteSpacing.xl)
                    Text(title).font(EnteTypography.display2)
                        .accessibilityAddTraits(.isHeader)
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, EnteSpacing.xl)
                .padding(.vertical, header == nil ? EnteSpacing.sm : 0)
            }
            .ignoresSafeArea(.container, edges: header == nil ? [] : .top)
            .scrollDismissesKeyboard(.interactively)
            VStack(spacing: EnteSpacing.md) { actions }
                .padding(.horizontal, EnteSpacing.xl)
                .padding(.vertical, EnteSpacing.md)
        }
        .font(EnteTypography.body)
        .foregroundStyle(palette.text)
    }
}
