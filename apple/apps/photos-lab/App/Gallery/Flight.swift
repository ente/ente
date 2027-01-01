import UIKit

struct Tile {
    let frame: CGRect
    let radius: CGFloat
}

final class Flight: UIView {
    private let mover = UIView()
    private let backdrop = UIView()
    private let hero: UIView
    private var animators: [UIViewPropertyAnimator] = []
    private var onDone: (() -> Void)?
    var origin: CGFloat = 0

    init(_ hero: UIView, over window: UIWindow, darkness: CGFloat, leaving: [UIView]) {
        self.hero = hero
        super.init(frame: window.bounds)
        isUserInteractionEnabled = false
        overrideUserInterfaceStyle = .dark
        backdrop.frame = bounds
        backdrop.backgroundColor = .black
        backdrop.alpha = darkness
        mover.frame = bounds
        [backdrop, mover].forEach(addSubview)
        leaving.forEach(addSubview)
        mover.addSubview(hero)
        window.addSubview(self)
        UIView.animate(withDuration: GalleryMotion.quick) { leaving.forEach { $0.alpha = 0 } }
    }

    required init?(coder: NSCoder) { nil }

    func follow(_ offset: CGFloat) {
        mover.transform = CGAffineTransform(translationX: 0, y: origin - offset)
    }

    func land(on tile: Tile?, velocity: CGPoint, done: @escaping () -> Void) {
        onDone = done
        animators.append(GalleryMotion.settle.animate { self.backdrop.alpha = 0 })
        guard let tile else {
            animators.append(
                GalleryMotion.settle.animate(
                    {
                        self.hero.alpha = 0
                        self.hero.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
                    }, completion: { [weak self] in self?.finish() }))
            return
        }
        let center = CGPoint(x: tile.frame.midX, y: tile.frame.midY)
        func relative(_ speed: CGFloat, _ distance: CGFloat) -> CGFloat {
            abs(distance) < 1 ? 0 : max(-30, min(30, speed / distance))
        }
        let start = CGVector(
            dx: relative(velocity.x, center.x - hero.center.x),
            dy: relative(velocity.y, center.y - hero.center.y))
        animators.append(
            GalleryMotion.settle.animate(
                velocity: start, { self.hero.center = center },
                completion: { [weak self] in self?.finish() }))
        animators.append(
            GalleryMotion.settle.animate {
                self.hero.bounds.size = tile.frame.size
                self.hero.layer.cornerRadius = tile.radius
                self.hero.layoutIfNeeded()
            })
    }

    func cancel() {
        for animator in animators {
            animator.stopAnimation(true)
        }
        animators = []
        (hero as? PhotoView)?.clear()
        finish()
    }

    private func finish() {
        let done = onDone
        onDone = nil
        animators = []
        done?()
        removeFromSuperview()
    }
}
