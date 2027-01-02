import UIKit

final class Scrubber: UIView {
    private let handle = UIVisualEffectView()
    private let bubble = UIVisualEffectView()
    private let label = UILabel()
    private weak var grid: UICollectionView?
    private var title: (CGFloat) -> String? = { _ in nil }
    private var hiding: Task<Void, Never>?
    private var dragging = false
    private let tick = UISelectionFeedbackGenerator()
    var isEnabled = true { didSet { if !isEnabled { fade(to: 0) } } }

    func attach(to parent: UIView, grid: UICollectionView, title: @escaping (CGFloat) -> String?) {
        self.grid = grid
        self.title = title
        let effect: UIVisualEffect
        if #available(iOS 26, *) {
            effect = UIGlassEffect()
        } else {
            effect = UIBlurEffect(style: .systemThinMaterial)
        }
        for glass in [handle, bubble] {
            glass.effect = effect
            glass.clipsToBounds = true
            glass.layer.cornerCurve = .continuous
        }
        let arrows = UIImageView(image: UIImage(systemName: "chevron.up.chevron.down"))
        arrows.preferredSymbolConfiguration = .init(pointSize: 13, weight: .semibold)
        arrows.tintColor = .label
        arrows.contentMode = .center
        arrows.frame = CGRect(x: 0, y: 0, width: 34, height: 48)
        handle.contentView.addSubview(arrows)
        handle.layer.cornerRadius = 17
        handle.bounds.size = CGSize(width: 34, height: 48)
        label.font = .preferredFont(forTextStyle: .headline)
        label.textAlignment = .center
        bubble.contentView.addSubview(label)
        bubble.layer.cornerRadius = 19
        bubble.alpha = 0
        alpha = 0
        isHidden = true
        [handle, bubble].forEach(addSubview)
        parent.addSubview(self)
        let drag = UILongPressGestureRecognizer(target: self, action: #selector(dragged))
        drag.minimumPressDuration = 0
        handle.addGestureRecognizer(drag)
        accessibilityElementsHidden = true
    }

    private var track: (top: CGFloat, length: CGFloat) {
        guard let grid, let superview else { return (0, 1) }
        let inset = grid.adjustedContentInset
        let top = inset.top + 34, bottom = superview.bounds.height - inset.bottom - 34
        return (top, max(1, bottom - top))
    }

    private var range: (start: CGFloat, length: CGFloat) {
        guard let grid else { return (0, 1) }
        let inset = grid.adjustedContentInset
        return (
            -inset.top,
            max(1, grid.contentSize.height + inset.bottom + inset.top - grid.bounds.height)
        )
    }

    func follow() {
        guard isEnabled, let grid, let superview else { return }
        let part = min(1, max(0, (grid.contentOffset.y - range.start) / range.length))
        frame = CGRect(
            x: superview.bounds.width - 38, y: track.top + part * track.length - 24, width: 34,
            height: 48)
        handle.frame.origin = .zero
        guard !dragging, grid.isDragging || grid.isDecelerating else { return }
        if alpha == 0 { fade(to: 1) }
        hideLater()
    }

    @objc private func dragged(_ drag: UILongPressGestureRecognizer) {
        guard let grid, let superview else { return }
        switch drag.state {
        case .began:
            dragging = true
            hiding?.cancel()
            tick.prepare()
            grid.setContentOffset(grid.contentOffset, animated: false)
            showMonth()
            GalleryMotion.lively.animate { self.bubble.alpha = 1 }
        case .changed:
            let part = min(1, max(0, (drag.location(in: superview).y - track.top) / track.length))
            grid.contentOffset.y = range.start + part * range.length
            showMonth()
        default:
            dragging = false
            GalleryMotion.settle.animate { self.bubble.alpha = 0 }
            hideLater()
        }
    }

    private func showMonth() {
        guard let grid, let month = title(grid.contentOffset.y), month != label.text else { return }
        if label.text != nil { tick.selectionChanged() }
        label.text = month
        let width = label.intrinsicContentSize.width + 32
        bubble.frame = CGRect(x: -width - 12, y: 5, width: width, height: 38)
        label.frame = bubble.bounds
    }

    private func hideLater() {
        hiding?.cancel()
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.fade(to: 0)
        }
    }

    private func fade(to alpha: CGFloat) {
        if alpha > 0 { isHidden = false }
        GalleryMotion.settle.animate {
            self.alpha = alpha
        } completion: { [weak self] in
            self?.isHidden = self?.alpha == 0
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        alpha > 0 && bounds.insetBy(dx: -8, dy: -8).contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        self.point(inside: point, with: event) ? handle : nil
    }
}
