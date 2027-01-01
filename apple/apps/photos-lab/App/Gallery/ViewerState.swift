import CoreGraphics

protocol ViewerElement: Sendable {
    associatedtype ID: Hashable & Sendable
    var viewerID: ID { get }
    var viewerRevision: String { get }
    var viewerEpoch: UInt64 { get }
    var viewerHasMedia: Bool { get }
    func isContentEquivalent(to other: Self) -> Bool
}

struct ViewerContent<ID: Hashable & Sendable>: Equatable, Sendable {
    let id: ID
    let revision: String
    let epoch: UInt64
}

extension ViewerElement {
    var viewerContent: ViewerContent<ID> {
        ViewerContent(id: viewerID, revision: viewerRevision, epoch: viewerEpoch)
    }
}

struct ViewerLayout: Sendable {
    enum ReleaseAction: Equatable, Sendable {
        case close
        case zoomToCard
        case zoomToFull
        case settle
    }

    private var isLandscape: Bool
    private(set) var controlsHidden: Bool

    init(landscape: Bool) {
        isLandscape = landscape
        controlsHidden = landscape
    }

    var showsCard: Bool { !isLandscape }
    var isFullScreen: Bool { isLandscape || controlsHidden }
    var chromeAlpha: CGFloat { controlsHidden ? 0 : 1 }

    @discardableResult
    mutating func rotate(toLandscape landscape: Bool, isZoomed: Bool) -> Bool {
        guard landscape != isLandscape else { return false }
        isLandscape = landscape
        controlsHidden = landscape || isZoomed
        return true
    }

    // Returns nil in landscape to toggle chrome without zooming.
    mutating func tap(fullness: CGFloat) -> Bool? {
        if isLandscape {
            controlsHidden.toggle()
            return nil
        }
        controlsHidden = fullness < 0.5
        return controlsHidden
    }

    mutating func doubleTap(isZoomed: Bool) {
        controlsHidden = isLandscape || !isZoomed
    }

    func chromeAlpha(scale: CGFloat, fullness: CGFloat) -> CGFloat {
        if isLandscape {
            guard !controlsHidden else { return 0 }
            return scale < 1 ? max(0, 1 - (1 - scale) * 6) : max(0, 1 - (scale - 1) * 4)
        }
        return scale < 1 ? max(0, 1 - (1 - scale) * 6) : 1 - fullness
    }

    mutating func releasePinch(
        scale: CGFloat, fullScale: CGFloat, fullness: CGFloat, isZoomed: Bool
    ) -> ReleaseAction {
        if scale < 0.85 { return .close }
        if isLandscape {
            if scale < 1 { return .zoomToFull }
            if isZoomed { controlsHidden = true }
            return .settle
        }
        if scale < fullScale {
            controlsHidden = fullness > 0.5
            return controlsHidden ? .zoomToFull : .zoomToCard
        }
        controlsHidden = true
        return .settle
    }
}

struct ViewerState<Element: ViewerElement>: Sendable {
    enum Presentation: Equatable, Sendable {
        case photo
        case details
        case dismissingDetails
    }

    struct StayEffect: Equatable, Sendable {
        let windowChanged: Bool
        let stopMedia: Bool
        let startMedia: ViewerContent<Element.ID>?
        let sharpen: Bool
    }

    enum RefreshOutcome: Equatable, Sendable {
        case none
        case deferred
        case cleared
        case stay(StayEffect)
        case moveOn
    }

    enum DeleteOutcome: Equatable, Sendable {
        case ignore
        case moveOn
        case leave
    }

    enum DetailsDismissOutcome: Equatable, Sendable {
        case ignore
        case stayInDetails
        case returnToPhoto
    }

    // Keeps UIScrollView contentSize within reliable bounds on libraries of 10k+ photos.
    let reach: Int
    let edgeMargin: Int

    private(set) var items: [Element]
    private(set) var window: Range<Int>
    private(set) var index: Int
    private(set) var isCleared = false
    private(set) var presentation: Presentation = .photo
    private(set) var activeMedia: ViewerContent<Element.ID>?
    private(set) var deferred: [Element]?

    init(items: [Element], start: Element.ID, reach: Int = 1500, edgeMargin: Int = 100) {
        self.reach = reach
        self.edgeMargin = edgeMargin
        self.items = items
        let place = items.firstIndex { $0.viewerID == start } ?? 0
        window = Self.window(around: place, of: items.count, reach: reach)
        index = place - window.lowerBound
    }

    var globalIndex: Int { window.lowerBound + index }

    var current: Element? {
        let place = globalIndex
        return items.indices.contains(place) ? items[place] : nil
    }

    static func window(around place: Int, of count: Int, reach: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let clamped = min(max(place, 0), count - 1)
        return max(0, clamped - reach)..<min(count, clamped + reach + 1)
    }

    @discardableResult
    mutating func turn(to newIndex: Int) -> Bool {
        guard !isCleared, newIndex != index, newIndex >= 0, newIndex < window.count else {
            return false
        }
        index = newIndex
        activeMedia = nil
        return true
    }

    mutating func refresh(
        _ newItems: [Element], isReading: Bool, busy: Bool = false
    ) -> RefreshOutcome {
        guard !newItems.isEmpty else {
            clearForRevocation()
            return .cleared
        }
        guard !busy, presentation == .photo else {
            deferred = newItems
            return .deferred
        }
        return applyNonEmpty(newItems, isReading: isReading)
    }

    mutating func rested(isReading: Bool, busy: Bool = false) -> RefreshOutcome {
        guard !busy, presentation == .photo else { return .none }

        var windowChanged = false
        var stopMedia = false
        var startMedia: ViewerContent<Element.ID>?

        if let pending = deferred {
            deferred = nil
            switch applyNonEmpty(pending, isReading: isReading) {
            case .moveOn:
                return .moveOn
            case .stay(let effect):
                windowChanged = effect.windowChanged
                stopMedia = effect.stopMedia
                startMedia = effect.startMedia
            case .none, .deferred, .cleared:
                break
            }
        }

        guard !isCleared, let current else { return .none }

        let place = globalIndex
        let near = Self.window(around: place, of: items.count, reach: reach)
        if min(index, window.count - 1 - index) < edgeMargin, near != window {
            window = near
            index = place - near.lowerBound
            windowChanged = true
        }

        if startMedia == nil, current.viewerHasMedia, activeMedia != current.viewerContent {
            activeMedia = current.viewerContent
            startMedia = activeMedia
        }

        return .stay(
            StayEffect(
                windowChanged: windowChanged, stopMedia: stopMedia, startMedia: startMedia,
                sharpen: true))
    }

    mutating func finishDelete(deletedID: Element.ID, busy: Bool = false) -> DeleteOutcome {
        guard !isCleared, !busy, presentation == .photo, let current,
            current.viewerID == deletedID
        else {
            return .ignore
        }
        let rest = items.filter { $0.viewerID != deletedID }
        guard !rest.isEmpty else {
            activeMedia = nil
            deferred = nil
            items = []
            window = 0..<0
            index = 0
            return .leave
        }
        applyMoveOn(to: rest)
        return .moveOn
    }

    mutating func openDetails() -> Bool {
        guard !isCleared, presentation == .photo else { return false }
        presentation = .details
        return true
    }

    mutating func beginDetailsDismiss() -> Bool {
        guard presentation == .details else { return false }
        presentation = .photo
        return true
    }

    mutating func beginInteractiveDetailsDismiss() -> Bool {
        guard presentation == .details else { return false }
        presentation = .dismissingDetails
        return true
    }

    mutating func endDetailsDismiss(cancelled: Bool) -> DetailsDismissOutcome {
        guard presentation == .dismissingDetails else { return .ignore }
        if cancelled {
            presentation = .details
            return .stayInDetails
        }
        presentation = .photo
        return .returnToPhoto
    }

    mutating func didDismissDetails() -> Bool {
        guard presentation != .photo else { return false }
        presentation = .photo
        return true
    }

    mutating func clearForRevocation() {
        activeMedia = nil
        deferred = nil
        isCleared = true
        presentation = .photo
    }

    mutating func prune(authorizedIDs: Set<Element.ID>) -> Bool {
        if let pending = deferred {
            let kept = pending.filter { authorizedIDs.contains($0.viewerID) }
            deferred = kept.isEmpty ? nil : kept
        }
        guard !isCleared, let old = current else { return false }
        guard authorizedIDs.contains(old.viewerID) else {
            clearForRevocation()
            return true
        }
        let kept = items.filter { authorizedIDs.contains($0.viewerID) }
        guard kept.count != items.count,
            let place = kept.firstIndex(where: { $0.viewerID == old.viewerID })
        else { return false }
        items = kept
        window = Self.window(around: place, of: kept.count, reach: reach)
        index = place - window.lowerBound
        return false
    }

    private mutating func applyNonEmpty(
        _ newItems: [Element], isReading: Bool
    ) -> RefreshOutcome {
        guard let old = current,
            let place = newItems.firstIndex(where: { $0.viewerID == old.viewerID })
        else {
            guard !(isReading && isCleared) else { return .none }
            applyMoveOn(to: newItems)
            return .moveOn
        }
        let wasCleared = isCleared
        isCleared = false
        let newCurrent = newItems[place]
        let oldPlace = globalIndex
        let nextWindow: Range<Int>
        let nextIndex: Int
        if !wasCleared, newItems.count == items.count, place == oldPlace {
            nextWindow = window
            nextIndex = index
        } else {
            nextWindow = Self.window(around: place, of: newItems.count, reach: reach)
            nextIndex = place - nextWindow.lowerBound
        }
        let contentChanged =
            wasCleared || !old.isContentEquivalent(to: newCurrent)
            || old.viewerHasMedia != newCurrent.viewerHasMedia
        let windowChanged =
            wasCleared || nextWindow != window || nextIndex != index
            || !Self.sameWindowContent(items[window], newItems[nextWindow])
        items = newItems
        window = nextWindow
        index = nextIndex
        let stopMedia = contentChanged && activeMedia != nil
        let startMedia: ViewerContent<Element.ID>?
        if contentChanged || activeMedia == nil {
            activeMedia = newCurrent.viewerHasMedia ? newCurrent.viewerContent : nil
            startMedia = activeMedia
        } else {
            activeMedia = newCurrent.viewerHasMedia ? newCurrent.viewerContent : nil
            startMedia = nil
        }
        return .stay(
            StayEffect(
                windowChanged: windowChanged, stopMedia: stopMedia, startMedia: startMedia,
                sharpen: contentChanged))
    }

    private mutating func applyMoveOn(to newItems: [Element]) {
        let oldPlace = globalIndex
        activeMedia = nil
        deferred = nil
        isCleared = false
        items = newItems
        let nextPlace = min(max(oldPlace, 0), newItems.count - 1)
        window = Self.window(around: nextPlace, of: newItems.count, reach: reach)
        index = nextPlace - window.lowerBound
    }

    private static func sameWindowContent(
        _ old: ArraySlice<Element>, _ new: ArraySlice<Element>
    ) -> Bool {
        old.count == new.count
            && zip(old, new).allSatisfy {
                $0.isContentEquivalent(to: $1) && $0.viewerHasMedia == $1.viewerHasMedia
            }
    }
}

enum ViewerPages {
    static func visibleIndices(
        offset: CGFloat, pageWidth: CGFloat, count: Int
    ) -> ClosedRange<Int>? {
        guard count > 0, pageWidth > 0 else { return nil }
        let clamped = min(max(offset, 0), CGFloat(count - 1) * pageWidth)
        let epsilon: CGFloat = 0.01
        let first = Int(((clamped + epsilon) / pageWidth).rounded(.down))
        let last = min(
            count - 1, Int(((clamped + pageWidth - epsilon) / pageWidth).rounded(.up)) - 1)
        return first...last
    }
}

enum PageZoom {
    struct State: Equatable, Sendable {
        let viewport: CGSize
        let card: CGSize
        let fullScale: CGFloat
        let zoomScale: CGFloat
        let contentOffset: CGPoint

        var maxScale: CGFloat { fullScale * 4 }
        var isZoomed: Bool { zoomScale > fullScale + 0.01 }
    }

    static func fullScale(viewport: CGSize, card: CGSize) -> CGFloat {
        min(viewport.width / card.width, viewport.height / card.height)
    }

    static func resting(viewport: CGSize, card: CGSize, full: Bool) -> State {
        let scale = fullScale(viewport: viewport, card: card)
        let zoom = full ? scale : 1
        let offset = centeredOffset(viewport: viewport, card: card, zoomScale: zoom)
        return State(
            viewport: viewport, card: card, fullScale: scale, zoomScale: zoom,
            contentOffset: offset)
    }

    static func resized(
        from old: State, toViewport viewport: CGSize, card: CGSize, full: Bool
    ) -> State {
        guard old.isZoomed else {
            return resting(viewport: viewport, card: card, full: full)
        }
        let nextFull = fullScale(viewport: viewport, card: card)
        let maxScale = nextFull * 4
        let ratio = old.zoomScale / old.fullScale
        let nextZoom = min(maxScale, max(nextFull, nextFull * ratio))

        let oldWidth = old.card.width * old.zoomScale
        let oldHeight = old.card.height * old.zoomScale
        let focusX = min(max((old.contentOffset.x + old.viewport.width / 2) / oldWidth, 0), 1)
        let focusY = min(max((old.contentOffset.y + old.viewport.height / 2) / oldHeight, 0), 1)

        let newWidth = card.width * nextZoom
        let newHeight = card.height * nextZoom
        let insetX = max(0, (viewport.width - newWidth) / 2)
        let insetY = max(0, (viewport.height - newHeight) / 2)

        let offsetX: CGFloat =
            insetX > 0
            ? -insetX
            : min(max(focusX * newWidth - viewport.width / 2, 0), newWidth - viewport.width)
        let offsetY: CGFloat =
            insetY > 0
            ? -insetY
            : min(max(focusY * newHeight - viewport.height / 2, 0), newHeight - viewport.height)

        return State(
            viewport: viewport, card: card, fullScale: nextFull, zoomScale: nextZoom,
            contentOffset: CGPoint(x: offsetX, y: offsetY))
    }

    private static func centeredOffset(
        viewport: CGSize, card: CGSize, zoomScale: CGFloat
    ) -> CGPoint {
        let insetX = max(0, (viewport.width - card.width * zoomScale) / 2)
        let insetY = max(0, (viewport.height - card.height * zoomScale) / 2)
        return CGPoint(x: -insetX, y: -insetY)
    }
}
