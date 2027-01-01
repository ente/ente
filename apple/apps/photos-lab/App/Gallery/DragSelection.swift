import UIKit

final class DragSelection: NSObject, UIGestureRecognizerDelegate {
    private let grid: UICollectionView
    private let changed: () -> Void
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(dragged))
    private var start: IndexPath?
    private var selecting = true
    private var before = Set<IndexPath>()
    private var link: CADisplayLink?

    init(grid: UICollectionView, changed: @escaping () -> Void) {
        self.grid = grid
        self.changed = changed
        super.init()
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        pan.isEnabled = false
        grid.addGestureRecognizer(pan)
        grid.panGestureRecognizer.require(toFail: pan)
    }

    var isEnabled: Bool {
        get { pan.isEnabled }
        set {
            pan.isEnabled = newValue
            if !newValue { stopScrolling() }
        }
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        let speed = pan.velocity(in: grid)
        return abs(speed.x) > abs(speed.y)
    }

    private var selected: Set<IndexPath> { Set(grid.indexPathsForSelectedItems ?? []) }

    @objc private func dragged() {
        switch pan.state {
        case .began:
            let move = pan.translation(in: grid), finger = pan.location(in: grid)
            start = grid.indexPathForItem(at: CGPoint(x: finger.x - move.x, y: finger.y - move.y))
            guard let start else { return }
            before = selected
            selecting = !before.contains(start)
            stopScrolling()
            let link = CADisplayLink(target: self, selector: #selector(scroll))
            link.add(to: .main, forMode: .common)
            self.link = link
            update()
        case .changed: update()
        default:
            stopScrolling()
        }
    }

    private func stopScrolling() {
        link?.invalidate()
        link = nil
    }

    private func update() {
        guard let start, let end = grid.indexPathForItem(at: pan.location(in: grid)) else { return }
        let range = min(start, end)...max(start, end)
        var goal = before.filter { !range.contains($0) }
        if selecting {
            for section in range.lowerBound.section...range.upperBound.section {
                let count = grid.numberOfItems(inSection: section)
                let first = section == range.lowerBound.section ? range.lowerBound.item : 0
                let last =
                    section == range.upperBound.section
                    ? min(range.upperBound.item + 1, count) : count
                if first < last {
                    goal.formUnion((first..<last).map { IndexPath(item: $0, section: section) })
                }
            }
        }
        let now = selected
        guard goal != now else { return }
        goal.subtracting(now).forEach {
            grid.selectItem(at: $0, animated: false, scrollPosition: [])
        }
        now.subtracting(goal).forEach { grid.deselectItem(at: $0, animated: false) }
        changed()
    }

    @objc private func scroll(_ link: CADisplayLink) {
        let clear = grid.bounds.inset(by: grid.adjustedContentInset),
            finger = pan.location(in: grid).y
        let edge: CGFloat = 60
        let past =
            finger < clear.minY + edge
            ? finger - clear.minY - edge
            : finger > clear.maxY - edge ? finger - clear.maxY + edge : 0
        guard past != 0 else { return }
        let top = -grid.adjustedContentInset.top
        let bottom = max(
            top, grid.contentSize.height + grid.adjustedContentInset.bottom - grid.bounds.height)
        let step = past * 12 * (link.targetTimestamp - link.timestamp)
        grid.contentOffset.y = max(top, min(grid.contentOffset.y + step, bottom))
        update()
    }
}
