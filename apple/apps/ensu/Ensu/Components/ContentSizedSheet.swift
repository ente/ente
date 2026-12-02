import SwiftUI
import UIKit

// Sum intrinsic content and fixed controls in local coordinates. The detent
// never feeds its own height back into the measurement during a transition.
private struct SheetHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value += nextValue()
    }
}

struct SheetScrollView<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(spacing: 0, content: content)
                .measuredSheetContent()
        }
    }
}

extension View {
    func measuredSheetContent() -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: SheetHeight.self, value: geometry.size.height)
            }
        }
    }

    func sheetPage(navigationBar: Bool = true) -> some View {
        modifier(SheetPage(navigationBar: navigationBar))
    }

    func contentSizedSheet() -> some View {
        modifier(ContentSizedSheet())
    }
}

private struct FittedHeight: EnvironmentKey {
    static let defaultValue: Binding<CGFloat>? = nil
}

extension EnvironmentValues {
    fileprivate var fittedSheetHeight: Binding<CGFloat>? {
        get { self[FittedHeight.self] }
        set { self[FittedHeight.self] = newValue }
    }
}

private struct ContentSizedSheet: ViewModifier {
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .environment(\.fittedSheetHeight, $height)
            .presentationDetents([height > 0 ? .height(height) : .large])
    }
}

// Report each destination independently. Both pages are in the navigation
// stack during a push or pop, so their heights must not be added together.
private struct SheetPage: ViewModifier {
    let navigationBar: Bool
    @Environment(\.fittedSheetHeight) private var sheetHeight
    @State private var inset: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var isVisible = false

    func body(content: Content) -> some View {
        let fitted = ceil(contentHeight + inset)
        content
            .background(alignment: .top) {
                if navigationBar {
                    NavigationInsetReader(inset: $inset)
                        .frame(height: 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onPreferenceChange(SheetHeight.self) { contentHeight = $0 }
            .transformPreference(SheetHeight.self) { $0 = 0 }
            .onAppear {
                isVisible = true
                if contentHeight > 0 { sheetHeight?.wrappedValue = fitted }
            }
            .onDisappear { isVisible = false }
            .onChange(of: fitted) { height in
                if isVisible && contentHeight > 0 { sheetHeight?.wrappedValue = height }
            }
    }
}

private struct NavigationInsetReader: UIViewControllerRepresentable {
    @Binding var inset: CGFloat

    func makeUIViewController(context: Context) -> Reader { Reader() }

    func updateUIViewController(_ controller: Reader, context: Context) {
        controller.onMeasure = { value in
            if inset != value { inset = value }
        }
        controller.view.setNeedsLayout()
    }

    // Each navigation destination has its own hosting controller. Its safe area
    // includes the native bar and any search field, even while the sheet moves.
    final class Reader: UIViewController {
        var onMeasure: ((CGFloat) -> Void)?

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            guard view.window != nil, let parent else { return }
            let top = parent.view.safeAreaInsets.top
            DispatchQueue.main.async { [weak self] in self?.onMeasure?(top) }
        }
    }
}
