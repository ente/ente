import UIKit

final class TileCell: UICollectionViewCell {
    let photoView = PhotoView()
    private let heart = UIImageView(image: UIImage(systemName: "heart.fill"))
    private let mark = UIButton(type: .custom)
    private let tick = UIImageView()
    private var wasSelected = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        heart.preferredSymbolConfiguration = .init(pointSize: 12, weight: .semibold)
        var style = UIButton.Configuration.plain()
        style.contentInsets = .zero
        style.imagePadding = 3
        style.baseForegroundColor = .white
        style.preferredSymbolConfigurationForImage = .init(pointSize: 11, weight: .semibold)
        style.titleTextAttributesTransformer = .init {
            var text = $0
            text.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            return text
        }
        mark.configuration = style
        mark.isUserInteractionEnabled = false
        for view in [heart, mark] {
            view.tintColor = .white
            view.layer.shadowOpacity = 0.5
            view.layer.shadowRadius = 3
            view.layer.shadowOffset = .zero
        }
        tick.alpha = 0
        photoView.backgroundColor = .systemGray5
        [photoView, heart, mark, tick].forEach(contentView.addSubview)
        isAccessibilityElement = true
        accessibilityTraits = .image
    }

    required init?(coder: NSCoder) { nil }

    func show(_ photo: Photo, from gallery: LocalGalleryModel, pixels: Int, hidden: Bool) {
        heart.isHidden = !photo.isFavorite
        mark.isHidden = photo.mark == nil
        if let kind = photo.mark {
            mark.configuration?.image = kind.symbol.flatMap { UIImage(systemName: $0) }
            mark.configuration?.title = kind == .animated ? Strings.gif : photo.duration?.clock
        }
        photoView.isHidden = hidden
        accessibilityLabel = Strings.photo(photo)
        photoView.show(photo, from: gallery, pixels: pixels, settle: true)
        setNeedsLayout()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        wasSelected = false
        photoView.clear()
    }

    override func apply(_ attributes: UICollectionViewLayoutAttributes) {
        super.apply(attributes)
        photoView.radius = (attributes as? TileAttributes)?.radius ?? 0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }

    private func place() {
        let inset =
            configurationState.isSelected && configurationState.isEditing
            ? min(10, bounds.width * 0.08) : 0
        photoView.frame = bounds.insetBy(dx: inset, dy: inset)
        let roomy: CGFloat = bounds.width > 60 ? 1 : 0
        if roomy > 0, !heart.isHidden {
            heart.sizeToFit()
            heart.frame.origin = CGPoint(
                x: photoView.frame.minX + 7, y: photoView.frame.maxY - heart.bounds.height - 6)
        }
        if roomy > 0, !mark.isHidden {
            mark.sizeToFit()
            mark.frame.origin = CGPoint(
                x: photoView.frame.maxX - mark.bounds.width - 7,
                y: photoView.frame.maxY - mark.bounds.height - 6)
        }
        heart.alpha = roomy
        mark.alpha = configurationState.isEditing ? 0 : roomy
        let side = min(26, bounds.width * 0.4)
        tick.bounds.size = CGSize(width: side, height: side)
        tick.center = CGPoint(x: bounds.maxX - side / 2 - 5, y: bounds.maxY - side / 2 - 5)
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        guard state.isEditing || wasSelected || tick.alpha > 0 else { return }
        let selected = state.isSelected && state.isEditing
        tick.image = UIImage(systemName: selected ? "checkmark.circle.fill" : "circle")
        tick.tintColor = .white
        if selected {
            tick.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
                pointSize: 22, weight: .semibold
            )
            .applying(UIImage.SymbolConfiguration(paletteColors: [.white, tintColor]))
        } else {
            tick.preferredSymbolConfiguration = .init(pointSize: 22, weight: .regular)
        }
        accessibilityTraits = selected ? [.image, .selected] : .image
        if selected != wasSelected {
            wasSelected = selected
            if window != nil, state.isEditing {
                tick.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
                GalleryMotion.pop.animate { self.tick.transform = .identity }
            }
        }
        guard window != nil else {
            tick.alpha = state.isEditing ? 1 : 0
            return
        }
        GalleryMotion.settle.animate {
            self.tick.alpha = state.isEditing ? 1 : 0
            self.place()
        }
    }
}

extension Photo.Mark {
    fileprivate var symbol: String? {
        switch self {
        case .video, .animated: nil
        case .slowMotion: "slowmo"
        case .timeLapse: "timelapse"
        case .burst: "square.stack.3d.down.right.fill"
        case .panorama: "pano.fill"
        }
    }
}

extension Duration {
    var clock: String {
        formatted(.time(pattern: self < .seconds(3600) ? .minuteSecond : .hourMinuteSecond))
    }
}
