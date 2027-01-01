import SwiftUI
import UIKit

struct GallerySpring: Sendable {
    let duration: Double
    let bounce: Double

    var animation: Animation {
        if #available(iOS 17, *) {
            return .spring(duration: duration, bounce: bounce)
        }
        return .spring(response: duration, dampingFraction: max(0.01, 1 - bounce))
    }

    @MainActor @discardableResult
    func animate(
        velocity: CGVector = .zero, _ changes: @escaping () -> Void,
        completion: (() -> Void)? = nil
    ) -> UIViewPropertyAnimator {
        let timing = UISpringTimingParameters(
            mass: 1, stiffness: pow(2 * .pi / duration, 2),
            damping: 4 * .pi * (1 - bounce) / duration, initialVelocity: velocity)
        let animator = UIViewPropertyAnimator(duration: 0, timingParameters: timing)
        animator.addAnimations(changes)
        if let completion { animator.addCompletion { _ in completion() } }
        animator.startAnimation()
        return animator
    }
}

enum GalleryMotion {
    static let quick = 0.12
    static let settle = GallerySpring(duration: 0.30, bounce: 0)
    static let lively = GallerySpring(duration: 0.33, bounce: 0.25)
    static let pop = GallerySpring(duration: 0.20, bounce: 0.4)
}
