import EnteComponents
import SwiftUI

struct AccountPage<Content: View, Actions: View>: View {
    @Environment(\.entePalette) private var palette
    let title: String
    let leading: Leading?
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
            FormPage(title, header: EmptyView?.none) {
                content
            } actions: {
                actions
            }
            .background(palette.background.ignoresSafeArea())
            .toolbar {
                if let leading {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(action: leading.action) { Image(systemName: leading.image) }
                            .accessibilityLabel(leading.label)
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
