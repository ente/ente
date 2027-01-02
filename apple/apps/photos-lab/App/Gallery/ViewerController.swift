import Combine
import EnteComponents
import SwiftUI
import UIKit

extension Photo: ViewerElement {
    var viewerID: String { id }
    var viewerRevision: String { revision }
    var viewerEpoch: UInt64 { epoch }
    var viewerHasMedia: Bool { media == .video || media == .livePhoto || mark == .animated }
}

final class ViewerController: UIViewController {
    private let gallery: LocalGalleryModel
    private var state: ViewerState<Photo>
    private weak var stage: LibraryController?
    private var layout = ViewerLayout(landscape: false)
    private var opened = false
    private var movingOn = false
    private var repositioning = false
    private var lastSize = CGSize.zero
    private var lastSafeInsets = UIEdgeInsets.zero
    private var portraitTopInset: CGFloat = 0

    private let backdrop = UIView()
    private let pager = UIScrollView()
    private var pages: [Photo.ID: PageView] = [:]
    private let top = UIView()
    private let bottom = UIView()
    private let dateLabel = UILabel()
    private let timeLabel = UILabel()
    private var watching: AnyCancellable?
    private lazy var strip = Filmstrip(gallery: gallery, photos: photos)
    private let video = VideoBar()
    private var media: PageMedia?
    private lazy var back = RoundButton("chevron.backward", Strings.back) { [weak self] in
        self?.close()
    }
    private lazy var send = RoundButton("square.and.arrow.up", Strings.share) { [weak self] in
        self?.sharePhoto()
    }
    private lazy var info = RoundButton("info", Strings.details) { [weak self] in
        self?.showDetails()
    }
    private lazy var heart = RoundButton("heart", Strings.favorite) { [weak self] in
        self?.toggleFavorite()
    }
    private lazy var bin = RoundButton("trash", Strings.delete) { [weak self] in
        self?.deletePhoto()
    }
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(dragged))

    private var hero: PhotoView?
    private var flight: UIViewPropertyAnimator?
    private var grip = CGPoint.zero
    private var gripSize = CGSize.zero

    init(gallery: LocalGalleryModel, photos: [Photo], start: Photo.ID, stage: LibraryController) {
        self.gallery = gallery
        self.stage = stage
        state = ViewerState(items: photos, start: start)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalPresentationCapturesStatusBarAppearance = true
        overrideUserInterfaceStyle = .dark
    }

    required init?(coder: NSCoder) { nil }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var prefersStatusBarHidden: Bool {
        layout.controlsHidden && state.presentation == .photo
    }
    override var prefersHomeIndicatorAutoHidden: Bool { layout.controlsHidden }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }

    private var photos: [Photo] { Array(state.items[state.window]) }
    private var currentPhoto: Photo? { state.current }
    private var page: PageView? { currentPhoto.flatMap { pages[$0.id] } }
    private var isBusy: Bool {
        !opened || movingOn || hero != nil || pager.isDragging || pager.isDecelerating
            || strip.isMoving
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        backdrop.backgroundColor = .black
        backdrop.alpha = 0
        pager.backgroundColor = .clear
        pager.isPagingEnabled = true
        pager.showsHorizontalScrollIndicator = false
        pager.showsVerticalScrollIndicator = false
        pager.contentInsetAdjustmentBehavior = .never
        pager.delegate = self
        [backdrop, pager, top, bottom].forEach(view.addSubview)
        setUpChrome()
        pager.alpha = 0
        setChrome(0)
        strip.onScrub = { [weak self] in self?.jump(to: $0) }
        strip.onRest = { [weak self] in self?.rested() }
        watching = gallery.downloads.sink { [weak self] _ in self?.showTime() }

        pan.delegate = self
        view.addGestureRecognizer(pan)
        pager.panGestureRecognizer.require(toFail: pan)
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: self, action: #selector(tapped))
        single.require(toFail: double)
        [double, single].forEach(pager.addGestureRecognizer)
        NotificationCenter.default.addObserver(
            self, selector: #selector(leftApp), name: UIApplication.didEnterBackgroundNotification,
            object: nil)
    }

    private func setUpChrome() {
        dateLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        timeLabel.font = .systemFont(ofSize: 12)
        timeLabel.textColor = .secondaryLabel
        timeLabel.adjustsFontSizeToFitWidth = true
        timeLabel.minimumScaleFactor = 0.8
        for label in [dateLabel, timeLabel] {
            label.textAlignment = .center
            label.layer.shadowOpacity = 0.6
            label.layer.shadowRadius = 4
            label.layer.shadowOffset = .zero
            top.addSubview(label)
        }
        [back, send, info].forEach(top.addSubview)
        [heart, strip, bin, video].forEach(bottom.addSubview)
    }

    @objc private func leftApp() { media?.player?.pause() }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed else { return }
        stopMedia()
        clearPages()
        strip.clear()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let safe = view.safeAreaInsets
        let sizeChanged = size != lastSize
        let safeChanged = safe != lastSafeInsets
        guard sizeChanged || safeChanged else { return }

        let firstLayout = lastSize == .zero
        let isLandscape = size.width > size.height
        var orientationChanged = false
        if firstLayout {
            layout = ViewerLayout(landscape: isLandscape)
        } else if sizeChanged {
            orientationChanged = layout.rotate(
                toLandscape: isLandscape, isZoomed: page?.isZoomed ?? false)
        }
        lastSize = size
        lastSafeInsets = safe
        if !isLandscape, !prefersStatusBarHidden, safe.top > 0 {
            portraitTopInset = safe.top
        }

        backdrop.frame = view.bounds
        layoutChrome(width: size.width, height: size.height, safe: safe)

        if orientationChanged || (firstLayout && layout.controlsHidden) {
            if state.presentation == .photo, hero == nil {
                setChrome(layout.chromeAlpha)
            }
            setNeedsStatusBarAppearanceUpdate()
            setNeedsUpdateOfHomeIndicatorAutoHidden()
        }

        if sizeChanged {
            repositioning = true
            let pagerSize = CGSize(width: size.width + PageView.gap, height: size.height)
            pager.bounds = CGRect(origin: .zero, size: pagerSize)
            pager.center = CGPoint(x: pagerSize.width / 2, y: pagerSize.height / 2)
            repositioning = false
            if !state.isCleared {
                positionPager()
                updateHeroForLayout(orientationChanged: orientationChanged)
                if firstLayout { showPhotoDetails(animated: false) }
            }
            strip.layoutIfNeeded()
            strip.follow(CGFloat(state.index))
        } else if !state.isCleared {
            fitPages()
            updateHeroForLayout(orientationChanged: false)
        }
    }

    private func updateHeroForLayout(orientationChanged: Bool) {
        guard let hero, let photo = currentPhoto else { return }
        if flight != nil {
            settleHero {
                if orientationChanged, self.state.presentation == .photo {
                    self.setChrome(self.layout.chromeAlpha)
                }
            }
        } else if pan.state != .began, pan.state != .changed {
            let target = rest(for: photo)
            hero.frame = target.frame
            hero.radius = target.radius
        }
    }

    private func fitPages() {
        for existing in pages.values {
            guard let photo = existing.photo else { continue }
            existing.fit(
                card: pageCardSize(photo), showsCard: layout.showsCard, full: layout.isFullScreen)
        }
    }

    private func layoutChrome(width: CGFloat, height: CGFloat, safe: UIEdgeInsets) {
        let lead = max(16, safe.left)
        let trail = max(16, safe.right)
        let labelInset = max(lead, trail) + 96
        top.frame = CGRect(x: 0, y: max(safe.top, 8), width: width, height: 52)
        bottom.frame = CGRect(
            x: 0, y: height - max(safe.bottom, 16) - 94, width: width, height: 94)
        back.frame.origin = CGPoint(x: lead, y: 4)
        info.frame.origin = CGPoint(x: width - trail - 44, y: 4)
        send.frame.origin = CGPoint(x: width - trail - 96, y: 4)
        dateLabel.frame = CGRect(
            x: labelInset, y: 6, width: max(0, width - labelInset * 2), height: 20)
        timeLabel.frame = CGRect(
            x: labelInset, y: 26, width: max(0, width - labelInset * 2), height: 16)
        let barLead = max(6, safe.left)
        let barTrail = max(6, safe.right)
        video.frame = CGRect(
            x: barLead, y: 0, width: max(0, width - barLead - barTrail), height: 40)
        heart.frame.origin = CGPoint(x: lead, y: 47)
        bin.frame.origin = CGPoint(x: width - trail - 44, y: 47)
        strip.frame = CGRect(
            x: lead + 56, y: 44, width: max(0, width - lead - trail - 112), height: 50)
    }

    private func positionPager() {
        let width = pager.bounds.width
        guard width > 0 else { return }
        repositioning = true
        pager.contentSize = CGSize(
            width: CGFloat(state.window.count) * width, height: pager.bounds.height)
        pager.contentOffset = CGPoint(x: CGFloat(state.index) * width, y: 0)
        repositioning = false
        syncPages()
    }

    private func syncPages() {
        guard !state.isCleared, pager.bounds.height > 0,
            let visible = ViewerPages.visibleIndices(
                offset: pager.contentOffset.x, pageWidth: pager.bounds.width,
                count: state.window.count)
        else {
            clearPages()
            return
        }
        var keep: Set<Photo.ID> = []
        for item in visible {
            keep.insert(state.items[state.window.lowerBound + item].id)
        }
        for (id, existing) in pages where !keep.contains(id) {
            existing.clear()
            existing.removeFromSuperview()
            pages.removeValue(forKey: id)
        }
        let pageWidth = pager.bounds.width
        let pageHeight = pager.bounds.height
        for item in visible {
            let photo = state.items[state.window.lowerBound + item]
            let frame = CGRect(
                x: CGFloat(item) * pageWidth, y: 0, width: pageWidth, height: pageHeight)
            if let existing = pages[photo.id] {
                if existing.frame.size != frame.size {
                    existing.frame = frame
                    existing.resize(
                        card: pageCardSize(photo), showsCard: layout.showsCard,
                        full: layout.isFullScreen)
                } else if existing.frame.origin != frame.origin {
                    existing.frame.origin = frame.origin
                }
            } else {
                let page = PageView(frame: frame)
                page.delegate = self
                page.show(
                    photo, from: gallery, card: pageCardSize(photo), showsCard: layout.showsCard,
                    full: layout.isFullScreen)
                pager.addSubview(page)
                pages[photo.id] = page
            }
        }
    }

    private func clearPages() {
        for existing in pages.values {
            existing.clear()
            existing.removeFromSuperview()
        }
        pages.removeAll()
    }

    private func fitted(_ photo: Photo, in area: CGRect) -> CGRect {
        let width = min(area.width, area.height * photo.ratio)
        let height = width / photo.ratio
        return CGRect(
            x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
    }

    private func card(_ photo: Photo) -> CGRect {
        let safe = view.safeAreaInsets
        let topInset = max(safe.top, portraitTopInset)
        let dx = max(16, max(safe.left, safe.right))
        let dy = max(topInset, safe.bottom) + 58
        return fitted(photo, in: view.bounds.insetBy(dx: dx, dy: dy))
    }

    private func pageCardSize(_ photo: Photo) -> CGSize {
        (layout.showsCard ? card(photo) : fitted(photo, in: view.bounds)).size
    }

    private func lifted(_ photo: Photo, height: CGFloat) -> CGRect {
        let safe = view.safeAreaInsets
        let lead = max(16, max(safe.left, safe.right))
        let area = CGRect(
            x: lead, y: safe.top + 10, width: view.bounds.width - lead * 2, height: height)
        let frame = fitted(photo, in: area)
        return frame.offsetBy(dx: 0, dy: area.minY - frame.minY)
    }

    private func rest(for photo: Photo) -> (frame: CGRect, radius: CGFloat) {
        switch state.presentation {
        case .photo:
            return layout.isFullScreen
                ? (fitted(photo, in: view.bounds), 0)
                : (card(photo), PageView.cardRadius)
        case .details, .dismissingDetails:
            let height = view.bounds.height * 0.5 - view.safeAreaInsets.top - 42
            return (lifted(photo, height: height), 24)
        }
    }

    private func takeHero(
        for targetPhoto: Photo? = nil, from sourcePage: PageView? = nil
    ) -> PhotoView {
        if let hero {
            let radius = hero.layer.presentation()?.cornerRadius
            flight?.stopAnimation(true)
            flight = nil
            if let radius { hero.radius = radius }
            return hero
        }
        let photo = targetPhoto ?? currentPhoto
        let activePage = sourcePage ?? page
        let hero = PhotoView()
        hero.isUserInteractionEnabled = false
        hero.borrow(
            activePage?.photoView.image ?? photo.flatMap { gallery.inMemory($0)?.image },
            for: photo, from: gallery)
        media?.cover(hero, gestureHost: nil)
        if let activePage {
            hero.frame = activePage.photoView.convert(activePage.photoView.bounds, to: view)
            hero.radius = activePage.photoView.radius * activePage.scroll.zoomScale
        } else if let photo {
            let resting = rest(for: photo)
            hero.frame = resting.frame
            hero.radius = resting.radius
        }
        view.insertSubview(hero, belowSubview: top)
        pager.alpha = 0
        self.hero = hero
        return hero
    }

    private func dropHero() {
        flight?.stopAnimation(true)
        flight = nil
        hero?.clear()
        hero?.removeFromSuperview()
        hero = nil
        backdrop.alpha = 1
        pager.alpha = 1
        setChrome(layout.chromeAlpha)
    }

    private func settleHero(alongside: @escaping () -> Void = {}) {
        guard let photo = currentPhoto else { return dropHero() }
        let hero = takeHero()
        let target = rest(for: photo)
        flight = GalleryMotion.settle.animate {
            hero.frame = target.frame
            hero.radius = target.radius
            self.backdrop.alpha = 1
            alongside()
        } completion: { [weak self] in
            self?.landHero()
        }
    }

    private func landHero() {
        flight = nil
        guard state.presentation == .photo, let hero else { return }
        if !state.isCleared, let page, let photo = currentPhoto {
            page.fit(
                card: pageCardSize(photo), showsCard: layout.showsCard, full: layout.isFullScreen)
            media?.cover(page.photoView, gestureHost: page)
        }
        pager.alpha = 1
        hero.removeFromSuperview()
        self.hero = nil
        rested()
    }

    private func setChrome(_ alpha: CGFloat) {
        top.alpha = alpha
        bottom.alpha = alpha
    }

    func open() {
        opened = true
        view.layoutIfNeeded()
        guard !state.isCleared, let photo = currentPhoto else {
            rested()
            return
        }
        guard let tile = stage?.tile(for: photo.id), !UIAccessibility.isReduceMotionEnabled else {
            UIView.animate(withDuration: 0.2) {
                self.backdrop.alpha = 1
                self.pager.alpha = 1
                self.setChrome(self.layout.chromeAlpha)
            }
            return rested()
        }
        let hero = takeHero()
        hero.frame = tile.frame
        hero.radius = tile.radius
        stage?.hide(photo.id)
        settleHero()
        UIView.animate(withDuration: 0.2, delay: 0.14, options: .allowUserInteraction) {
            self.setChrome(self.layout.chromeAlpha)
        }
    }

    private func close(velocity: CGPoint = .zero) {
        guard gallery.isActive, let window = view.window else { return leave() }
        guard let photo = currentPhoto else { return leave() }
        let hero = takeHero()
        self.hero = nil
        let stage = stage
        let tile = stage?.tile(for: photo.id)
        media?.player?.pause()
        let reduced = UIAccessibility.isReduceMotionEnabled
        let flight = Flight(
            hero, over: window, darkness: backdrop.alpha, leaving: [top, bottom])
        stage?.adopt(flight)
        dismiss(animated: false)
        flight.land(on: reduced ? nil : tile, velocity: velocity) { stage?.hide(nil) }
    }

    @objc private func tapped() {
        guard !state.isCleared, state.presentation == .photo, hero == nil, let page else { return }
        let zoomToFull = layout.tap(fullness: page.fullness)
        if let zoomToFull {
            page.zoom(to: zoomToFull ? page.fullScale : 1)
        }
        UIView.animate(withDuration: 0.2) {
            if zoomToFull == nil { self.setChrome(self.layout.chromeAlpha) }
            self.setNeedsStatusBarAppearanceUpdate()
        }
        setNeedsUpdateOfHomeIndicatorAutoHidden()
    }

    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        guard !state.isCleared, state.presentation == .photo, hero == nil, let page else { return }
        let zoomed = page.isZoomed
        layout.doubleTap(isZoomed: zoomed)
        page.zoom(
            to: zoomed ? 1 : page.fullScale * 2.4,
            at: zoomed ? nil : tap.location(in: page.photoView))
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
    }

    @objc private func dragged(_ pan: UIPanGestureRecognizer) {
        guard !state.isCleared else { return }
        let move = pan.translation(in: view)
        let finger = pan.location(in: view)
        switch pan.state {
        case .began:
            let hero = takeHero()
            grip = CGPoint(
                x: (finger.x - hero.frame.minX) / hero.frame.width,
                y: (finger.y - hero.frame.minY) / hero.frame.height)
            gripSize = hero.frame.size
        case .changed:
            guard let hero else { return }
            let down = max(0, move.y)
            let scale = 1 - min(1, down / 600) * 0.45
            let resistance: CGFloat = move.y < 0 ? 0.5 : 1
            let size = CGSize(width: gripSize.width * scale, height: gripSize.height * scale)
            hero.frame = CGRect(
                x: finger.x - move.x * (1 - resistance) - grip.x * size.width,
                y: finger.y - move.y * (1 - resistance) - grip.y * size.height, width: size.width,
                height: size.height)
            hero.radius = max(hero.radius, min(PageView.cardRadius, down / 2))
            backdrop.alpha = 1 - min(1, down / 300)
            setChrome(layout.controlsHidden ? 0 : 1 - min(1, abs(move.y) / 80))
        case .ended, .cancelled:
            let speed = pan.velocity(in: view)
            if pan.state == .ended, move.y > 110 || speed.y > 750 {
                close(velocity: speed)
            } else if pan.state == .ended, move.y < -50 || speed.y < -750 {
                if !showDetails() { settleHero { self.setChrome(self.layout.chromeAlpha) } }
            } else {
                settleHero { self.setChrome(self.layout.chromeAlpha) }
            }
        default: break
        }
    }

    private func jump(to index: Int) {
        guard !state.isCleared, pager.bounds.width > 0 else { return }
        repositioning = true
        pager.contentOffset.x = CGFloat(index) * pager.bounds.width
        repositioning = false
        turned(to: index)
        syncPages()
    }

    private func turned(to index: Int) {
        guard state.turn(to: index), let photo = currentPhoto else { return }
        stopMedia()
        _ = stage?.tile(for: photo.id)
        stage?.hide(photo.id)
        showPhotoDetails(animated: true)
    }

    private func rested() {
        perform { state.rested(isReading: gallery.loading, busy: isBusy) }
    }

    private func startMedia(for target: ViewerContent<Photo.ID>) {
        guard let photo = currentPhoto, photo.viewerContent == target,
            media?.content != target, let media = PageMedia(photo)
        else { return }
        stopMedia()
        self.media = media
        media.load(photo, from: gallery) { [weak self, weak media] in
            guard let self, let media, self.media === media else { return }
            if let hero {
                media.cover(hero, gestureHost: nil)
            } else if let page {
                media.cover(page.photoView, gestureHost: page)
            }
            video.control(media.player)
            showTime()
        }
    }

    private func stopMedia() {
        media?.stop()
        media = nil
        video.control(nil)
    }

    func refresh(_ photos: [Photo]) {
        perform { state.refresh(photos, isReading: gallery.loading, busy: isBusy) }
    }

    func clearForVisibility() {
        state.clearForRevocation()
        applyCleared()
    }

    func prune(authorizedIDs: Set<Photo.ID>) {
        if state.prune(authorizedIDs: authorizedIDs) {
            applyCleared()
            return
        }
        var removed = false
        for (id, existing) in pages where !authorizedIDs.contains(id) {
            existing.clear()
            existing.removeFromSuperview()
            pages.removeValue(forKey: id)
            removed = true
        }
        if !state.isCleared {
            if removed {
                pager.panGestureRecognizer.isEnabled = false
                pager.panGestureRecognizer.isEnabled = true
            }
            pager.setContentOffset(pager.contentOffset, animated: false)
            positionPager()
            strip.update(photos: photos, at: state.index)
        }
        if presentedViewController is UIActivityViewController {
            dismiss(animated: false)
        }
    }

    private func perform(_ change: () -> ViewerState<Photo>.RefreshOutcome) {
        let wasCleared = state.isCleared
        let previousPhoto = currentPhoto
        let previousPage = page
        switch change() {
        case .none, .deferred:
            break
        case .cleared:
            applyCleared()
        case .moveOn:
            applyMoveOn(
                wasCleared: wasCleared, previousPhoto: previousPhoto, previousPage: previousPage)
        case .stay(let effect):
            applyStay(effect, wasCleared: wasCleared, previousPhoto: previousPhoto)
        }
    }

    private func applyCleared() {
        movingOn = false
        stopMedia()
        clearPages()
        strip.clear()
        dropHero()
        pager.setContentOffset(pager.contentOffset, animated: false)
        view.isUserInteractionEnabled = false
        pan.isEnabled = false
        pan.isEnabled = true
        dateLabel.text = nil
        timeLabel.text = nil
        guard let presented = presentedViewController else { return }
        if let coordinator = presented.transitionCoordinator {
            presented.view.isHidden = true
            coordinator.animate(alongsideTransition: nil) { [weak self, weak presented] _ in
                Task { @MainActor in
                    if let self, let presented, self.presentedViewController === presented {
                        presented.dismiss(animated: false)
                    }
                }
            }
        } else {
            presented.dismiss(animated: false)
        }
    }

    private func applyStay(
        _ effect: ViewerState<Photo>.StayEffect, wasCleared: Bool, previousPhoto: Photo?
    ) {
        view.isUserInteractionEnabled = true
        if effect.stopMedia { stopMedia() }
        if effect.windowChanged {
            positionPager()
            strip.update(photos: photos, at: state.index)
        }
        if let photo = currentPhoto, wasCleared || photo != previousPhoto {
            page?.update(
                photo, from: gallery, card: pageCardSize(photo), showsCard: layout.showsCard,
                full: layout.isFullScreen)
            showPhotoDetails(
                animated: false,
                updateFavorite: wasCleared || previousPhoto?.isFavorite != photo.isFavorite)
        }
        if let target = effect.startMedia {
            startMedia(for: target)
        } else if !effect.stopMedia, let photo = currentPhoto {
            media?.adopt(photo.viewerContent)
        }
        if effect.sharpen { page?.sharpen() }
    }

    private func applyMoveOn(
        wasCleared: Bool, previousPhoto: Photo?, previousPage: PageView?
    ) {
        guard let photo = currentPhoto else { return }
        let leaving = wasCleared ? nil : takeHero(for: previousPhoto, from: previousPage)
        stopMedia()
        view.isUserInteractionEnabled = true
        if leaving != nil { hero = nil }
        positionPager()
        strip.update(photos: photos, at: state.index)
        showPhotoDetails(animated: false)
        stage?.hide(photo.id)
        guard let leaving else {
            pager.alpha = 1
            rested()
            return
        }
        movingOn = true
        pager.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        GalleryMotion.settle.animate {
            leaving.alpha = 0
            leaving.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
            self.pager.alpha = 1
            self.pager.transform = .identity
        } completion: { [weak self] in
            leaving.removeFromSuperview()
            self?.movingOn = false
            self?.rested()
        }
    }

    func leave(animated: Bool = true) {
        stopMedia()
        clearPages()
        strip.clear()
        dropHero()
        stage?.hide(nil)
        presentingViewController?.dismiss(animated: animated)
    }

    private func showPhotoDetails(animated: Bool, updateFavorite: Bool = true) {
        guard !state.isCleared, let photo = currentPhoto else { return }
        let update = {
            self.dateLabel.text = Strings.day(photo.date)
            self.showTime()
        }
        if animated {
            UIView.transition(
                with: top, duration: 0.15,
                options: [.transitionCrossDissolve, .allowUserInteraction],
                animations: update)
        } else {
            update()
        }
        if updateFavorite { showFavorite(photo.isFavorite) }
    }

    private func showTime() {
        guard isViewLoaded, !state.isCleared, let photo = currentPhoto else { return }
        if let fraction = gallery.downloads.value[photo.id] {
            timeLabel.text = Strings.downloading(fraction)
        } else if let failure = media?.failure {
            timeLabel.text = failure
        } else {
            timeLabel.text = photo.date.formatted(date: .omitted, time: .shortened)
        }
    }

    private func showFavorite(_ favorite: Bool) {
        heart.symbol = favorite ? "heart.fill" : "heart"
        heart.tintColor = favorite ? view.tintColor : .white
        heart.accessibilityLabel = favorite ? Strings.unfavorite : Strings.favorite
    }

    private func toggleFavorite() {
        guard gallery.isActive, !state.isCleared, let photo = currentPhoto else { return }
        let favorite = heart.symbol == "heart"
        showFavorite(favorite)
        if favorite {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            heart.imageView?.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
            GalleryMotion.pop.animate { self.heart.imageView?.transform = .identity }
        }
        Task {
            let done = await setFavorite(favorite, [photo], in: gallery)
            if !done, !state.isCleared, let current = currentPhoto, current.id == photo.id {
                showFavorite(current.isFavorite)
            }
        }
    }

    private func sharePhoto() {
        guard gallery.isActive, !state.isCleared,
            send.configuration?.showsActivityIndicator != true,
            let photo = currentPhoto
        else { return }
        media?.player?.pause()
        send.configuration?.showsActivityIndicator = true
        Task {
            await share([photo], from: gallery)
            send.configuration?.showsActivityIndicator = false
        }
    }

    private func deletePhoto() {
        guard gallery.isActive, !state.isCleared, bin.isEnabled, let gone = currentPhoto else {
            return
        }
        media?.player?.pause()
        bin.isEnabled = false
        Task {
            defer { bin.isEnabled = true }
            guard await delete([gone], from: gallery) else { return }
            guard viewIfLoaded?.window != nil, !isBeingDismissed else { return }
            let previousPhoto = currentPhoto
            let previousPage = page
            switch state.finishDelete(deletedID: gone.id, busy: isBusy) {
            case .ignore:
                break
            case .leave:
                leave()
            case .moveOn:
                applyMoveOn(
                    wasCleared: false, previousPhoto: previousPhoto, previousPage: previousPage)
            }
        }
    }

    @discardableResult
    private func showDetails() -> Bool {
        guard let photo = currentPhoto, state.openDetails() else { return false }
        let sheet = UIHostingController(
            rootView: EnteTheme(app: .photos) {
                DetailsView(photo: photo)
            })
        sheet.overrideUserInterfaceStyle = .dark
        sheet.modalPresentationStyle = .pageSheet
        if let presentation = sheet.sheetPresentationController {
            presentation.detents = [.medium()]
            presentation.largestUndimmedDetentIdentifier = .medium
            presentation.overrideTraitCollection = UITraitCollection(userInterfaceStyle: .dark)
            presentation.prefersGrabberVisible = true
            presentation.delegate = self
        }
        settleHero { self.setChrome(0) }
        present(sheet, animated: true)
        return true
    }
}

extension ViewerController: UISheetPresentationControllerDelegate {
    func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
        let presented = presentationController.presentedViewController
        guard let coordinator = presented.transitionCoordinator, coordinator.isInteractive else {
            if state.beginDetailsDismiss() {
                settleHero { self.setChrome(self.layout.chromeAlpha) }
            }
            return
        }
        guard state.beginInteractiveDetailsDismiss() else { return }
        coordinator.notifyWhenInteractionChanges { [weak self] context in
            guard let self, !context.isInteractive else { return }
            switch state.endDetailsDismiss(cancelled: context.isCancelled) {
            case .ignore:
                break
            case .stayInDetails:
                settleHero { self.setChrome(0) }
            case .returnToPhoto:
                settleHero { self.setChrome(self.layout.chromeAlpha) }
            }
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if state.didDismissDetails() {
            settleHero { self.setChrome(self.layout.chromeAlpha) }
        }
    }
}

extension ViewerController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !repositioning, !state.isCleared, scrollView.bounds.width > 0 else { return }
        syncPages()
        guard scrollView.isTracking || scrollView.isDecelerating else { return }
        let position = scrollView.contentOffset.x / scrollView.bounds.width
        strip.follow(position)
        if !state.window.isEmpty {
            turned(to: min(max(Int(position.rounded()), 0), state.window.count - 1))
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { rested() }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool) {
        if !willDecelerate { rested() }
    }
}

extension ViewerController {
    func pageZoomed(_ page: PageView) {
        guard page === self.page, !state.isCleared else { return }
        let scale = page.scroll.zoomScale
        backdrop.alpha = min(1, max(0, (scale - 0.5) / 0.5))
        setChrome(layout.chromeAlpha(scale: scale, fullness: page.fullness))
    }

    func pageReleased(_ page: PageView) {
        guard page === self.page, !state.isCleared else { return }
        switch layout.releasePinch(
            scale: page.scroll.zoomScale, fullScale: page.fullScale, fullness: page.fullness,
            isZoomed: page.isZoomed)
        {
        case .close:
            return close()
        case .zoomToCard:
            page.zoom(to: 1)
        case .zoomToFull:
            page.zoom(to: page.fullScale)
        case .settle:
            if !layout.controlsHidden {
                UIView.animate(withDuration: 0.2) { self.setChrome(self.layout.chromeAlpha) }
            }
        }
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
    }
}

extension ViewerController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        let speed = pan.velocity(in: view)
        guard abs(speed.y) > abs(speed.x) * 1.2 else { return false }
        return !state.isCleared && state.presentation == .photo && page?.isZoomed != true
    }
}

private final class RoundButton: UIButton {
    init(_ symbol: String, _ label: String, act: @escaping () -> Void) {
        self.symbol = symbol
        super.init(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        var style: UIButton.Configuration
        if #available(iOS 26, *) {
            style = .glass()
        } else {
            style = .plain()
            style.background.visualEffect = UIBlurEffect(style: .systemThinMaterialDark)
        }
        style.cornerStyle = .capsule
        style.preferredSymbolConfigurationForImage = .init(pointSize: 16, weight: .semibold)
        style.contentInsets = .zero
        style.image = UIImage(systemName: symbol)
        style.baseForegroundColor = .white
        configuration = style
        tintColor = .white
        accessibilityLabel = label
        addAction(UIAction { _ in act() }, for: .primaryActionTriggered)
    }

    required init?(coder: NSCoder) { nil }

    var symbol: String {
        didSet { configuration?.image = UIImage(systemName: symbol) }
    }
}
