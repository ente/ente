import UIKit

extension UIFont {
    static func rounded(_ size: CGFloat, upTo limit: CGFloat) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: .heavy)
        let font = base.fontDescriptor.withDesign(.rounded).map {
            UIFont(descriptor: $0, size: size)
        }
        return UIFontMetrics.default.scaledFont(for: font ?? base, maximumPointSize: limit)
    }
}

final class MonthTitle: UICollectionReusableView {
    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .rounded(22, upTo: 28)
        label.adjustsFontForContentSizeCategory = true
        label.accessibilityTraits = .header
        addSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    var leading: CGFloat = 16 { didSet { if leading != oldValue { setNeedsLayout() } } }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = CGRect(
            x: leading, y: 0, width: max(0, bounds.width - leading * 2), height: bounds.height)
    }
}

final class MonthBar: UIView {
    static let reach: CGFloat = 40
    private let roll = UIView()
    private let resting: UIView
    private let docked = UILabel()
    private let arriving = UILabel()
    private let status = UILabel()
    private var shown: (title: String?, day: String?)

    init(resting: UIView) {
        self.resting = resting
        super.init(frame: CGRect(x: 0, y: 0, width: 230, height: 44))
        for label in [docked, arriving, status] {
            label.font = .rounded(22, upTo: 28)
            label.adjustsFontForContentSizeCategory = true
            label.adjustsFontSizeToFitWidth = true
            label.frame = bounds
        }
        resting.frame = bounds
        [resting, docked, arriving].forEach(roll.addSubview)
        [roll, status].forEach(addSubview)
        status.alpha = 0
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 230),
            heightAnchor.constraint(equalToConstant: 44),
        ])
        update(docked: nil, day: nil, arriving: nil, distance: .infinity)
    }

    required init?(coder: NSCoder) { nil }

    func update(docked title: String?, day: String?, arriving next: String?, distance: CGFloat) {
        let push = max(0, Self.reach - distance), leaving: UIView = title == nil ? resting : docked
        if let title, title != shown.title || day != shown.day { dock(title, day) }
        resting.isHidden = title != nil
        docked.isHidden = title == nil
        leaving.transform = CGAffineTransform(translationX: 0, y: -push)
        leaving.alpha = max(0, 1 - push / Self.reach * 1.3)
        arriving.text = next
        arriving.isHidden = distance > Self.reach
        arriving.transform = CGAffineTransform(translationX: 0, y: distance.isFinite ? distance : 0)
    }

    private func dock(_ title: String, _ day: String?) {
        shown = (title, day)
        let text = NSMutableAttributedString(string: title)
        if let day {
            let small = UIFontMetrics.default.scaledFont(
                for: .systemFont(ofSize: 15, weight: .semibold), maximumPointSize: 19)
            text.append(
                NSAttributedString(
                    string: "  " + day,
                    attributes: [.font: small, .foregroundColor: UIColor.secondaryLabel]))
        }
        docked.attributedText = text
    }

    func setStatus(_ text: String?) {
        if let text { status.text = text }
        UIView.animate(withDuration: 0.2) {
            self.status.alpha = text == nil ? 0 : 1
            self.roll.alpha = text == nil ? 1 : 0
        }
    }
}
