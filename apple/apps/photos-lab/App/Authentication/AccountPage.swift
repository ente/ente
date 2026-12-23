import EnteComponents
import SwiftUI

struct AccountPage<Content: View, Actions: View>: View {
    @Environment(\.entePalette) private var palette
    let title: String
    let onClose: () -> Void
    var actionsBottomPadding: CGFloat = EnteSpacing.lg
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(EnteTypography.heading2)
                .accessibilityAddTraits(.isHeader)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 56)
                .frame(maxWidth: .infinity, minHeight: 56)
                .overlay(alignment: .leading) {
                    IconAction(action: onClose) {
                        Image(systemName: "chevron.backward")
                    }
                    .accessibilityLabel(Strings.back)
                    .padding(.leading, 4)
                }
            ScrollView {
                VStack(alignment: .leading, spacing: 24) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, EnteSpacing.lg)
                    .padding(.top, 24)
                    .padding(.bottom, EnteSpacing.lg)
            }
            .scrollDismissesKeyboard(.interactively)
            VStack(spacing: EnteSpacing.sm) { actions }
                .padding(.horizontal, EnteSpacing.lg)
                .padding(.top, EnteSpacing.lg)
                .padding(.bottom, actionsBottomPadding)
        }
        .font(EnteTypography.body)
        .foregroundStyle(palette.text)
        .background(palette.background)
    }
}
