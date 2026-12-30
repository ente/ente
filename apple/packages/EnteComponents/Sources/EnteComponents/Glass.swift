import SwiftUI

public extension View {
    @ViewBuilder func glassCircle() -> some View {
        if #available(iOS 26, tvOS 26, *) {
            glassEffect(.regular.interactive(), in: .circle)
                .contentShape(Circle())
        } else {
            background(.regularMaterial, in: Circle())
                .contentShape(Circle())
        }
    }
}

#if os(iOS)
    public struct PlainToolbarItem<Content: View>: ToolbarContent {
        private let placement: ToolbarItemPlacement
        private let content: Content

        public init(placement: ToolbarItemPlacement, @ViewBuilder content: () -> Content) {
            self.placement = placement
            self.content = content()
        }

        public var body: some ToolbarContent {
            if #available(iOS 26, *) {
                ToolbarItem(placement: placement) { content }.sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: placement) { content }
            }
        }
    }
#endif
