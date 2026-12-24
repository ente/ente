import SwiftUI

public struct ListSection<Content: View>: View {
    @Environment(\.entePalette) private var palette
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        Section { content }.listRowBackground(palette.surface)
    }
}

#if os(iOS)
    public extension View {
        @ViewBuilder func listBackdrop<Backdrop: View>(
            @ViewBuilder _ backdrop: () -> Backdrop
        ) -> some View {
            let list = scrollContentBackground(.hidden).background(content: backdrop)
            if #available(iOS 17, *) {
                list.contentMargins(.top, EnteSpacing.sm, for: .scrollContent)
                    .listSectionSpacing(EnteSpacing.xl)
            } else {
                list
            }
        }
    }
#endif
