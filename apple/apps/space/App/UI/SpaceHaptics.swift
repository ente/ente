import UIKit

@MainActor
enum Haptics {
    static func tick() { UISelectionFeedbackGenerator().selectionChanged() }

    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }

    static func soft(_ intensity: CGFloat = 0.7) {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: intensity)
    }

    static func thud() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }

    static func knock(_ intensity: CGFloat = 1) {
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: intensity)
    }

    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }

    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }

    static func heart() {
        tap()
        Task {
            try? await Task.sleep(for: .milliseconds(90))
            thud()
        }
    }
}
