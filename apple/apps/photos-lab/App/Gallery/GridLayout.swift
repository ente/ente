import UIKit

struct GridStyle: Equatable {
    var columns: Int
    var original: Bool

    static let ladder = [2, 3, 5, 8]

    var isMosaic: Bool { original && columns <= 3 }
    var gap: CGFloat { isMosaic ? 5 : 2 }
    var margin: CGFloat { isMosaic ? 5 : 0 }
    var radius: CGFloat { isMosaic ? 8 : 0 }

    func next(moreColumns: Bool) -> GridStyle? {
        guard let step = Self.ladder.firstIndex(of: columns) else { return nil }
        let target = step + (moreColumns ? 1 : -1)
        guard Self.ladder.indices.contains(target) else { return nil }
        return GridStyle(columns: Self.ladder[target], original: original)
    }
}

struct Arrangement {
    static let titleHeight: CGFloat = 44

    let style: GridStyle
    private(set) var titles: [CGRect] = []
    private(set) var tiles: [[CGRect]] = []
    private(set) var height: CGFloat = 0

    init(_ months: [Month], style: GridStyle, width: CGFloat) {
        self.style = style
        let inner = width - 2 * style.margin
        for month in months {
            titles.append(CGRect(x: 0, y: height, width: width, height: Self.titleHeight))
            height += Self.titleHeight
            let placed =
                style.isMosaic
                ? MosaicLayout.place(
                    month.photos.map(\.ratio), columns: style.columns, width: inner, gap: style.gap)
                : MosaicLayout.squares(
                    month.photos.count, columns: style.columns, width: inner, gap: style.gap)
            tiles.append(placed.frames.map { $0.offsetBy(dx: style.margin, dy: height) })
            height += placed.height + 12
        }
    }

    func months(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        let first = titles.partition { $0.minY > top }, last = titles.partition { $0.minY > bottom }
        return max(0, first - 1)..<max(last, max(0, first - 1))
    }
}

extension RandomAccessCollection where Index == Int {
    fileprivate func partition(_ matches: (Element) -> Bool) -> Int {
        var low = startIndex, high = endIndex
        while low < high {
            let middle = (low + high) / 2
            if matches(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

final class TileAttributes: UICollectionViewLayoutAttributes {
    nonisolated(unsafe) var radius: CGFloat = 0

    override func copy(with zone: NSZone? = nil) -> Any {
        let copy = super.copy(with: zone)
        (copy as? TileAttributes)?.radius = radius
        return copy
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard super.isEqual(object), let other = object as? TileAttributes else { return false }
        return other.radius == radius
    }
}

final class GridLayout: UICollectionViewLayout {
    private struct Morph {
        let target: Arrangement
        let shift: CGFloat
        let from: CGPoint
        let to: CGPoint
        let goal: CGFloat
        let width: CGFloat
        var progress: CGFloat = 0

        private var middle: CGPoint {
            CGPoint(
                x: from.x + (to.x - from.x) * progress,
                y: from.y + (to.y - shift - from.y) * progress)
        }

        var leaving: CGAffineTransform { zoom(pow(goal, progress), from) }
        var arriving: CGAffineTransform { zoom(pow(goal, progress - 1), to) }

        private func zoom(_ scale: CGFloat, _ point: CGPoint) -> CGAffineTransform {
            let spare = width * (1 - scale)
            let x = max(min(spare, 0), min(middle.x - point.x * scale, max(spare, 0)))
            return CGAffineTransform(
                a: scale, b: 0, c: 0, d: scale, tx: x, ty: middle.y - point.y * scale)
        }
    }

    var months: [Month] = [] { didSet { arrangement = nil } }
    var style = GridStyle(columns: 3, original: true) { didSet { arrangement = nil } }
    private var arrangement: Arrangement?
    private var morph: Morph?
    private var inserted = Set<IndexPath>()
    private var deleted = Set<IndexPath>()

    override class var layoutAttributesClass: AnyClass { TileAttributes.self }

    private var width: CGFloat { collectionView?.bounds.width ?? 0 }

    var current: Arrangement {
        if let arrangement, arrangement.titles.first.map({ $0.width == width }) ?? true {
            return arrangement
        }
        let made = Arrangement(months, style: style, width: width)
        arrangement = made
        return made
    }

    override var collectionViewContentSize: CGSize { CGSize(width: width, height: current.height) }

    override func shouldInvalidateLayout(forBoundsChange bounds: CGRect) -> Bool {
        bounds.width != collectionView?.bounds.width
    }

    func beginMorph(to style: GridStyle, around anchor: IndexPath) {
        guard let collectionView else { return }
        let target = Arrangement(months, style: style, width: width)
        let from = current.tiles[anchor.section][anchor.item]
        let to = target.tiles[anchor.section][anchor.item]
        let inset = collectionView.adjustedContentInset, offset = collectionView.contentOffset.y
        let lowest = target.height + inset.bottom - collectionView.bounds.height
        let landing = max(-inset.top, min(offset + to.midY - from.midY, lowest))
        morph = Morph(
            target: target, shift: landing - offset, from: CGPoint(x: from.midX, y: from.midY),
            to: CGPoint(x: to.midX, y: to.midY),
            goal: CGFloat(self.style.columns) / CGFloat(style.columns), width: width)
        invalidateLayout()
    }

    var progress: CGFloat {
        get { morph?.progress ?? 0 }
        set {
            morph?.progress = newValue
            invalidateLayout()
        }
    }

    var isMorphing: Bool { morph != nil }

    var morphGoal: CGFloat? { morph?.goal }

    var morphWidth: CGFloat? { morph?.width }

    var arrivingStyle: GridStyle { morph?.target.style ?? style }

    var leaving: CGAffineTransform { morph?.leaving ?? .identity }

    func endMorph(commit: Bool) -> CGFloat {
        guard let morph else { return 0 }
        self.morph = nil
        guard commit else {
            invalidateLayout()
            return 0
        }
        style = morph.target.style
        arrangement = morph.target
        invalidateLayout()
        return morph.shift
    }

    func titleDocked(at y: CGFloat) -> Int? {
        let first = current.titles.indices.partition { titleMiddle($0) > y }
        return first > 0 ? first - 1 : nil
    }

    func titleMiddle(_ section: Int) -> CGFloat {
        guard let morph else { return current.titles[section].midY }
        let early = morph.progress < 0.5
        let middle = (early ? current : morph.target).titles[section].midY
        return CGPoint(x: 0, y: middle).applying(early ? morph.leaving : morph.arriving).y
    }

    override func layoutAttributesForElements(in rect: CGRect)
        -> [UICollectionViewLayoutAttributes]?
    {
        let shown = morph?.target ?? current
        let area = morph.map { rect.applying($0.arriving.inverted()) } ?? rect
        let reach = rect.insetBy(dx: 0, dy: -Arrangement.titleHeight)
        var found = current.titles.indices
            .filter { reach.minY...reach.maxY ~= titleMiddle($0) }.map(title)
        for section in shown.months(from: area.minY, to: area.maxY) {
            for item in shown.tiles[section].indices
            where shown.tiles[section][item].intersects(area) {
                found.append(tile(IndexPath(item: item, section: section)))
            }
        }
        return found
    }

    override func layoutAttributesForItem(at indexPath: IndexPath)
        -> UICollectionViewLayoutAttributes?
    {
        guard current.tiles.indices.contains(indexPath.section),
            current.tiles[indexPath.section].indices.contains(indexPath.item)
        else { return nil }
        return tile(indexPath)
    }

    override func layoutAttributesForSupplementaryView(ofKind kind: String, at indexPath: IndexPath)
        -> UICollectionViewLayoutAttributes?
    {
        current.titles.indices.contains(indexPath.section) ? title(indexPath.section) : nil
    }

    private func tile(_ path: IndexPath) -> TileAttributes {
        let attributes = TileAttributes(forCellWith: path)
        guard let morph else {
            attributes.frame = current.tiles[path.section][path.item]
            attributes.radius = current.style.radius
            return attributes
        }
        let zoom = morph.arriving
        attributes.frame = morph.target.tiles[path.section][path.item].applying(zoom)
        attributes.radius = morph.target.style.radius * zoom.a
        attributes.alpha = ZoomMorph.blend(goal: morph.goal, progress: morph.progress).cellAlpha
        return attributes
    }

    private func title(_ section: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            with: IndexPath(item: 0, section: section))
        attributes.frame = current.titles[section]
        attributes.center.y = titleMiddle(section)
        attributes.alpha = morph.map { max(0, min(1, abs($0.progress - 0.5) * 3.2 - 0.6)) } ?? 1
        attributes.zIndex = 2
        return attributes
    }

    override func prepare(forCollectionViewUpdates updates: [UICollectionViewUpdateItem]) {
        super.prepare(forCollectionViewUpdates: updates)
        inserted = Set(
            updates.filter { $0.updateAction == .insert }.compactMap(\.indexPathAfterUpdate))
        deleted = Set(
            updates.filter { $0.updateAction == .delete }.compactMap(\.indexPathBeforeUpdate))
    }

    override func finalizeCollectionViewUpdates() {
        super.finalizeCollectionViewUpdates()
        inserted = []
        deleted = []
    }

    override func initialLayoutAttributesForAppearingItem(at path: IndexPath)
        -> UICollectionViewLayoutAttributes?
    {
        let start = super.initialLayoutAttributesForAppearingItem(at: path)
        return inserted.contains(path) ? shrunk(layoutAttributesForItem(at: path)) : start
    }

    override func finalLayoutAttributesForDisappearingItem(at path: IndexPath)
        -> UICollectionViewLayoutAttributes?
    {
        let end = super.finalLayoutAttributesForDisappearingItem(at: path)
        return deleted.contains(path) ? shrunk(end) : end
    }

    private func shrunk(_ attributes: UICollectionViewLayoutAttributes?)
        -> UICollectionViewLayoutAttributes?
    {
        let copy = attributes?.copy() as? UICollectionViewLayoutAttributes
        copy?.alpha = 0
        copy?.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
        return copy
    }
}
