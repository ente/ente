import UIKit

final class PageView: UIView, UIScrollViewDelegate {
    static let gap: CGFloat = 20
    static let cardRadius: CGFloat = 30
    let photoView = PhotoView()
    let scroll = UIScrollView()
    weak var delegate: ViewerController?
    private(set) var fullScale: CGFloat = 1
    private(set) var photo: Photo?
    private var gallery: LocalGalleryModel?
    private var cardSize = CGSize.zero
    private var showsCard = true
    private var updatingLayout = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        scroll.delegate = self
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.minimumZoomScale = 0.4
        scroll.addSubview(photoView)
        addSubview(scroll)
        isAccessibilityElement = true
        accessibilityTraits = .image
    }

    required init?(coder: NSCoder) { nil }

    func show(
        _ photo: Photo, from gallery: LocalGalleryModel, card: CGSize, showsCard: Bool, full: Bool
    ) {
        self.gallery = gallery
        self.photo = photo
        accessibilityLabel = Strings.photo(photo)
        photoView.show(photo, from: gallery, pixels: PhotoSize.opened(photo))
        applyLayout(card: card, showsCard: showsCard, full: full, preserveZoom: false)
    }

    func update(
        _ photo: Photo, from gallery: LocalGalleryModel, card: CGSize, showsCard: Bool, full: Bool
    ) {
        if let current = self.photo, current.isContentEquivalent(to: photo) {
            self.gallery = gallery
            self.photo = photo
            accessibilityLabel = Strings.photo(photo)
            photoView.show(photo, from: gallery, pixels: PhotoSize.opened(photo))
            return
        }
        show(photo, from: gallery, card: card, showsCard: showsCard, full: full)
    }

    func resize(card: CGSize, showsCard: Bool, full: Bool) {
        applyLayout(card: card, showsCard: showsCard, full: full, preserveZoom: true)
    }

    func fit(card: CGSize, showsCard: Bool, full: Bool) {
        let safeCard = CGSize(width: max(1, card.width), height: max(1, card.height))
        guard cardSize != safeCard || self.showsCard != showsCard else { return }
        resize(card: card, showsCard: showsCard, full: full)
    }

    func clear() {
        photoView.clear()
        photo = nil
        gallery = nil
    }

    var fullness: CGFloat {
        guard showsCard else { return 1 }
        guard fullScale > 1.001 else { return scroll.zoomScale > 1 ? 1 : 0 }
        return min(1, max(0, (scroll.zoomScale - 1) / (fullScale - 1)))
    }

    var isZoomed: Bool { scroll.zoomScale > fullScale + 0.01 }

    func sharpen() {
        guard let gallery, let photo else { return }
        photoView.show(photo, from: gallery, pixels: PhotoSize.sharpest(photo))
    }

    private func applyLayout(card: CGSize, showsCard: Bool, full: Bool, preserveZoom: Bool) {
        let viewport = CGSize(
            width: max(1, bounds.width - Self.gap), height: max(1, bounds.height))
        let safeCard = CGSize(width: max(1, card.width), height: max(1, card.height))
        let target: PageZoom.State
        if preserveZoom, cardSize.width > 0, cardSize.height > 0, scroll.bounds.width > 0,
            scroll.bounds.height > 0
        {
            target = PageZoom.resized(
                from: PageZoom.State(
                    viewport: scroll.bounds.size, card: cardSize, fullScale: fullScale,
                    zoomScale: scroll.zoomScale, contentOffset: scroll.contentOffset),
                toViewport: viewport, card: safeCard, full: full)
        } else {
            target = PageZoom.resting(viewport: viewport, card: safeCard, full: full)
        }
        updatingLayout = true
        defer { updatingLayout = false }
        cardSize = safeCard
        self.showsCard = showsCard
        fullScale = target.fullScale
        scroll.frame = CGRect(origin: .zero, size: viewport)
        scroll.maximumZoomScale = target.maxScale
        scroll.zoomScale = 1
        photoView.frame = CGRect(origin: .zero, size: safeCard)
        scroll.contentSize = safeCard
        scroll.zoomScale = target.zoomScale
        settle()
        scroll.contentOffset = target.contentOffset
    }

    private func settle() {
        let content = CGSize(
            width: photoView.bounds.width * scroll.zoomScale,
            height: photoView.bounds.height * scroll.zoomScale)
        let x = max(0, (scroll.bounds.width - content.width) / 2)
        let y = max(0, (scroll.bounds.height - content.height) / 2)
        scroll.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        if x > 0 { scroll.contentOffset.x = -x }
        if y > 0 { scroll.contentOffset.y = -y }
        photoView.radius = Self.cardRadius * (1 - fullness) / max(scroll.zoomScale, 1)
        scroll.panGestureRecognizer.isEnabled = isZoomed
    }

    func zoom(to scale: CGFloat, at point: CGPoint? = nil) {
        GalleryMotion.settle.animate {
            if let point {
                let size = CGSize(
                    width: self.scroll.bounds.width / scale,
                    height: self.scroll.bounds.height / scale)
                self.scroll.zoom(
                    to: CGRect(
                        x: point.x - size.width / 2, y: point.y - size.height / 2,
                        width: size.width, height: size.height), animated: false)
            } else {
                self.scroll.zoomScale = scale
            }
            self.settle()
            self.delegate?.pageZoomed(self)
        } completion: { [weak self] in
            self?.sharpen()
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { photoView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard !updatingLayout else { return }
        settle()
        if scrollView.isZooming { delegate?.pageZoomed(self) }
    }

    func scrollViewDidEndZooming(
        _ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat
    ) {
        delegate?.pageReleased(self)
        sharpen()
    }
}
