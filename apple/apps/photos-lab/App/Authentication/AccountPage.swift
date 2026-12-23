import EnteComponents
import SwiftUI

struct AccountPage<Content: View, Actions: View>: View {
    @Environment(\.verticalSizeClass) private var height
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
        let hero = hero && height != .compact
        NavigationStack {
            FormPage(title, header: hero ? BrandHero().frame(height: 380) : nil) {
                content
            } actions: {
                actions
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
        .animation(.snappy, value: hero)
    }
}
