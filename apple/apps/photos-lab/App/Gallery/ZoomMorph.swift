import CoreGraphics
import Foundation

enum ZoomMorph {
    struct Blend: Equatable, Sendable {
        let cellAlpha: CGFloat
        let ghostAlpha: CGFloat
        let oldAboveCells: Bool
    }

    static func blend(goal: CGFloat, progress: CGFloat) -> Blend {
        let clamped = min(1, max(0, progress))
        if goal > 1 {
            let tail = min(1, max(0, (clamped - 0.85) / 0.12))
            return Blend(
                cellAlpha: smoothstep(clamped), ghostAlpha: 1 - smoothstep(tail),
                oldAboveCells: false)
        }
        return Blend(cellAlpha: 1, ghostAlpha: 1 - smoothstep(clamped), oldAboveCells: true)
    }

    static func progress(forScale scale: CGFloat, goal: CGFloat) -> CGFloat {
        guard scale > 0, goal > 0 else { return 0 }
        let logGoal = log(goal)
        guard abs(logGoal) > 0.0001 else { return 0 }
        return log(scale) / logGoal
    }

    static func progressVelocity(
        pinchVelocity: CGFloat, pinchScale: CGFloat, goal: CGFloat
    ) -> CGFloat {
        guard pinchVelocity.isFinite, goal > 0 else { return 0 }
        let denominator = max(pinchScale, 0.1) * log(goal)
        guard abs(denominator) > 0.0001 else { return 0 }
        return max(-8, min(8, pinchVelocity / denominator))
    }

    static func shouldCommit(progress: CGFloat, velocity: CGFloat) -> Bool {
        progress + velocity * 0.15 > 0.5
    }

    private static func smoothstep(_ value: CGFloat) -> CGFloat {
        value * value * (3 - 2 * value)
    }
}
