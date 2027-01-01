import QuartzCore
import UIKit

@MainActor final class SpringDriver: NSObject {
    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0
    private var position: (Double) -> CGFloat = { _ in 0 }
    private var target: CGFloat = 0
    private var change: (CGFloat) -> Void = { _ in }
    private var done: () -> Void = {}

    func run(
        from value: CGFloat, to target: CGFloat, velocity: CGFloat,
        change: @escaping (CGFloat) -> Void, done: @escaping () -> Void
    ) {
        stop()
        let speed = 2 * .pi / GalleryMotion.settle.duration, distance = value - target
        position = { time in
            target + (distance + (velocity + speed * distance) * time) * exp(-speed * time)
        }
        self.target = target
        self.change = change
        self.done = done
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = .init(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        start = CACurrentMediaTime()
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        let time = max(0, link.targetTimestamp - start), value = position(time)
        let settled =
            time > GalleryMotion.settle.duration * 4
            || (time > GalleryMotion.settle.duration && abs(value - target) < 0.001)
        if settled {
            stop()
            change(target)
            done()
        } else {
            change(value)
        }
    }
}
