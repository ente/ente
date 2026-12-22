import EnteComponents
import SwiftUI

struct AccountPage<Content: View, Actions: View>: View {
    @Environment(\.entePalette) private var palette
    let title: String
    let leading: Leading?
    var hero = false
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    struct Leading {
        let label: String
        let image: String
        let action: () -> Void

        static func back(_ action: @escaping () -> Void) -> Leading {
            Leading(label: Strings.back, image: "chevron.backward", action: action)
        }
        static func close(_ action: @escaping () -> Void) -> Leading {
            Leading(label: Strings.close, image: "xmark", action: action)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: EnteSpacing.xl) {
                    if hero { BrandHero().frame(height: 380).padding(.horizontal, -EnteSpacing.xl) }
                    Text(title).font(EnteTypography.display2)
                        .accessibilityAddTraits(.isHeader)
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, EnteSpacing.xl)
                .padding(.vertical, hero ? 0 : EnteSpacing.sm)
            }
            .ignoresSafeArea(.container, edges: hero ? .top : [])
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: EnteSpacing.md) { actions }
                    .padding(.horizontal, EnteSpacing.xl)
                    .padding(.vertical, EnteSpacing.md)
            }
            .background { Doodle() }
            .toolbar {
                if let leading {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(action: leading.action) { Image(systemName: leading.image) }
                            .accessibilityLabel(leading.label)
                    }
                }
            }
            .toolbarBackground(hero ? .hidden : .automatic, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
        }
        .font(EnteTypography.body)
        .foregroundStyle(palette.text)
        .animation(.snappy, value: hero)
    }
}
