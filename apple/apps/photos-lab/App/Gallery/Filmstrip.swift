import UIKit

final class Filmstrip: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    static let step: CGFloat = 46
    private let strip = UICollectionView(frame: .zero, collectionViewLayout: FanLayout())
    private let fade = CAGradientLayer()
    private let gallery: LocalGalleryModel
    private let tick = UISelectionFeedbackGenerator()
    private var current = 0
    private var photos: [Photo]
    var isMoving: Bool { strip.isDragging || strip.isDecelerating }
    var onScrub: (Int) -> Void = { _ in }
    var onRest: () -> Void = {}

    init(gallery: LocalGalleryModel, photos: [Photo]) {
        self.gallery = gallery
        self.photos = photos
        super.init(frame: .zero)
        strip.backgroundColor = .clear
        strip.showsHorizontalScrollIndicator = false
        strip.decelerationRate = .fast
        strip.dataSource = self
        strip.delegate = self
        strip.clipsToBounds = false
        strip.register(Thumb.self, forCellWithReuseIdentifier: "thumb")
        addSubview(strip)
        fade.colors = [UIColor.clear, .black, .black, .clear].map(\.cgColor)
        fade.locations = [0, 0.22, 0.78, 1]
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        layer.mask = fade
        isAccessibilityElement = false
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let place = position
        strip.frame = bounds
        let side = (bounds.width - Self.step) / 2
        strip.contentInset = UIEdgeInsets(top: 0, left: side, bottom: 0, right: side)
        fade.frame = bounds
        follow(place.isFinite ? place : CGFloat(current))
    }

    private var position: CGFloat {
        strip.bounds.width == 0
            ? .nan : (strip.contentOffset.x + strip.contentInset.left) / Self.step
    }

    func update(photos: [Photo], at index: Int) {
        let same =
            photos.count == self.photos.count
            && zip(photos, self.photos).allSatisfy { $0.isContentEquivalent(to: $1) }
        self.photos = photos
        if !same {
            strip.reloadData()
            strip.layoutIfNeeded()
        }
        follow(CGFloat(index))
    }

    func clear() {
        strip.setContentOffset(strip.contentOffset, animated: false)
        for case let cell as Thumb in strip.visibleCells { cell.photo.clear() }
        photos = []
        strip.reloadData()
    }

    func follow(_ position: CGFloat) {
        guard !isMoving else { return }
        current = Int(position.rounded())
        strip.contentOffset.x = position * Self.step - strip.contentInset.left
    }

    func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        photos.count
    }

    func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath)
        -> UICollectionViewCell
    {
        let cell = view.dequeueReusableCell(withReuseIdentifier: "thumb", for: path)
        (cell as? Thumb)?.photo.show(photos[path.item], from: gallery, pixels: 160, settle: true)
        return cell
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { tick.prepare() }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isMoving, !photos.isEmpty, position.isFinite else { return }
        let index = min(max(Int(position.rounded()), 0), photos.count - 1)
        guard index != current else { return }
        current = index
        tick.selectionChanged()
        onScrub(index)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { onRest() }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { onRest() }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { onRest() }
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView, withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        let inset = strip.contentInset.left
        targetContentOffset.pointee.x =
            ((targetContentOffset.pointee.x + inset) / Self.step).rounded() * Self.step - inset
    }

    func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) {
        guard path.item != current else { return }
        view.setContentOffset(
            CGPoint(x: CGFloat(path.item) * Self.step - view.contentInset.left, y: 0),
            animated: true)
        current = path.item
        onScrub(path.item)
    }
}

private final class Thumb: UICollectionViewCell {
    let photo = PhotoView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        photo.frame = bounds
        photo.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        photo.radius = 9
        photo.backgroundColor = .white.withAlphaComponent(0.12)
        contentView.addSubview(photo)
    }

    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
        super.prepareForReuse()
        photo.clear()
    }
}

private final class FanLayout: UICollectionViewLayout {
    private let side: CGFloat = 38

    private var count: Int { collectionView?.numberOfItems(inSection: 0) ?? 0 }

    override var collectionViewContentSize: CGSize {
        CGSize(
            width: CGFloat(count) * Filmstrip.step, height: collectionView?.bounds.height ?? 0)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { true }

    override func layoutAttributesForElements(in rect: CGRect)
        -> [UICollectionViewLayoutAttributes]?
    {
        let first = max(0, Int(rect.minX / Filmstrip.step))
        let last = min(count, Int(rect.maxX / Filmstrip.step) + 1)
        return first < last
            ? (first..<last).compactMap {
                layoutAttributesForItem(at: IndexPath(item: $0, section: 0))
            } : []
    }

    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard let collectionView else { return nil }
        let attributes = UICollectionViewLayoutAttributes(forCellWith: path)
        let middle = (CGFloat(path.item) + 0.5) * Filmstrip.step
        attributes.size = CGSize(width: side, height: side)
        attributes.center = CGPoint(x: middle, y: collectionView.bounds.midY)
        let away = max(-1.4, min(1.4, (middle - collectionView.bounds.midX) / 120))
        attributes.alpha = 1 - abs(away) * 0.35
        guard !UIAccessibility.isReduceMotionEnabled else { return attributes }
        var turn = CATransform3DIdentity
        turn.m34 = -1 / 400
        turn = CATransform3DRotate(turn, away * 52 * .pi / 180, 0, 1, 0)
        let scale = 1.08 - abs(away) * 0.2
        attributes.transform3D = CATransform3DScale(turn, scale, scale, 1)
        return attributes
    }
}
