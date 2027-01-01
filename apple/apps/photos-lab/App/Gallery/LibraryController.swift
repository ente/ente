import Combine
import EnteComponents
import SwiftUI
import UIKit

final class LibraryController: UIViewController {
    private let gallery: LocalGalleryModel
    private let album: Album?
    private let layout = GridLayout()
    private lazy var grid = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private lazy var source = makeSource()
    private let bar: MonthBar
    private let settling = SpringDriver()
    private var ghostHost: UIView?
    private var ghost: UIView?
    private var ghostTop: CGFloat = 0
    private var settlingToCommit = false
    private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
    private let scrubber = Scrubber()
    private lazy var dragSelection = DragSelection(grid: grid) { [weak self] in
        self?.selectionChanged()
    }
    private var months: [Month] = []
    private var hidden: Photo.ID?
    private weak var landing: Flight?
    private weak var viewer: ViewerController?
    private var watching: Set<AnyCancellable> = []
    private var reading: Task<Void, Never>?
    private var anchor: (id: Photo.ID, offset: CGFloat)?
    private let commitFeedback = UIImpactFeedbackGenerator(style: .light)
    private let profile: UIBarButtonItem?
    private lazy var status = UIHostingController(
        rootView: EnteTheme(app: .photos) {
            GalleryStatusPage(
                gallery: gallery, presenter: { [weak self] in self?.tabBarController })
        })
    private lazy var notice = UIHostingController(
        rootView: EnteTheme(app: .photos) {
            GalleryNotice(gallery: gallery, presenter: { [weak self] in self?.tabBarController })
        })

    init(
        gallery: LocalGalleryModel, album: Album? = nil, resting: UIView,
        profile: UIBarButtonItem? = nil
    ) {
        self.gallery = gallery
        self.album = album
        self.profile = profile
        bar = MonthBar(resting: resting)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        grid.frame = view.bounds
        grid.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        grid.backgroundColor = .clear
        grid.alwaysBounceVertical = true
        grid.showsVerticalScrollIndicator = false
        grid.allowsMultipleSelectionDuringEditing = true
        grid.delegate = self
        grid.dataSource = source
        view.addSubview(grid)
        setContentScrollView(grid)
        if #available(iOS 26, *) { grid.topEdgeEffect.style = .hard }
        grid.addGestureRecognizer(pinch)
        scrubber.attach(to: view, grid: grid) { [weak self] in self?.month(at: $0) }
        let titleItem = UIBarButtonItem(customView: bar)
        if #available(iOS 26, *) { titleItem.hidesSharedBackground = true }
        navigationItem.leftBarButtonItem = titleItem
        navigationItem.leftItemsSupplementBackButton = true
        showBrowsingItems()
        if album == nil { addStatus() }
        gallery.visibilityEvents.sink { [weak self] event in
            self?.handleVisibility(event)
        }.store(in: &watching)
        if album == nil {
            gallery.$months.sink { [weak self] in self?.show($0) }.store(in: &watching)
        } else {
            reloadAlbum()
            gallery.$syncGeneration.dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.reloadAlbum() }.store(in: &watching)
        }
        gallery.$loading.removeDuplicates().dropFirst().filter { !$0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.settled() }.store(in: &watching)
        gallery.$access.removeDuplicates().filter { !$0.canRead }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.leaveEverything()
                self?.leave()
            }.store(in: &watching)
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in self?.settleImmediately() }.store(in: &watching)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        settleImmediately()
    }

    override func viewWillTransition(
        to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator
    ) {
        settleImmediately()
        super.viewWillTransition(to: size, with: coordinator)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if album == nil, !notice.view.isHidden {
            notice.view.frame = CGRect(
                x: 0, y: -GalleryNotice.height, width: grid.bounds.width,
                height: GalleryNotice.height)
        }
        if let width = layout.morphWidth, width != grid.bounds.width {
            settleImmediately()
        } else {
            positionGhostHost()
        }
        updateTitles()
    }

    private func makeSource() -> UICollectionViewDiffableDataSource<Month.ID, Photo.ID> {
        let tile = UICollectionView.CellRegistration<TileCell, Photo.ID> {
            [weak self] cell, path, id in
            guard let self, let photo = photo(at: path) else { return }
            cell.show(photo, from: gallery, pixels: pixels(for: photo), hidden: id == hidden)
        }
        let title = UICollectionView.SupplementaryRegistration<MonthTitle>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] view, _, path in
            guard let self else { return }
            view.label.text = months[path.section].title
            view.leading = titleLeading
        }
        let source = UICollectionViewDiffableDataSource<Month.ID, Photo.ID>(collectionView: grid) {
            $0.dequeueConfiguredReusableCell(using: tile, for: $1, item: $2)
        }
        source.supplementaryViewProvider = { grid, _, path in
            grid.dequeueConfiguredReusableSupplementary(using: title, for: path)
        }
        return source
    }

    private func pixels(for photo: Photo) -> Int {
        min(PhotoSize.tile(columns: layout.arrivingStyle.columns), PhotoSize.opened(photo))
    }

    private func photo(at path: IndexPath) -> Photo? {
        guard months.indices.contains(path.section),
            months[path.section].photos.indices.contains(path.item)
        else { return nil }
        return months[path.section].photos[path.item]
    }

    private func reloadAlbum() {
        reading?.cancel()
        reading = nil
        guard let album, gallery.isActive, gallery.access.canRead, !gallery.months.isEmpty else {
            return show([])
        }
        reading = Task { [weak self, gallery] in
            guard let months = await gallery.months(in: album), !Task.isCancelled else { return }
            self?.show(months)
        }
    }

    private func settled() {
        anchor = nil
        Task { [weak self, reading] in
            await reading?.value
            guard let self, gallery.isActive, !gallery.loading, self.reading == reading else {
                return
            }
            if months.isEmpty { leave() } else { viewer?.refresh(months.flatMap(\.photos)) }
        }
    }

    private func leave() {
        viewer?.leave()
        if album != nil { navigationController?.popViewController(animated: true) }
    }

    private func show(_ months: [Month]) {
        settleImmediately(commit: months.isEmpty ? false : nil)
        let old = self.months
        if months.isEmpty { leaveEverything() }
        self.months = months
        layout.months = months
        var snapshot = NSDiffableDataSourceSnapshot<Month.ID, Photo.ID>()
        for month in months {
            snapshot.appendSections([month.id])
            snapshot.appendItems(month.photos.map(\.id))
        }
        let arrived = abs(months.photoCount - old.photoCount)
        if old.isEmpty || months.isEmpty || arrived > 200 {
            source.applySnapshotUsingReloadData(snapshot)
        } else {
            let before = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
            let after = Dictionary(uniqueKeysWithValues: months.map { ($0.id, $0) })
            let was = Dictionary(
                old.filter { after[$0.id] != $0 }.flatMap(\.photos).map { ($0.id, $0) }
            ) { first, _ in first }
            var reconfigured: [Photo.ID] = []
            for month in months where before[month.id] != month {
                reconfigured.append(
                    contentsOf: month.photos.filter { photo in
                        was[photo.id].map { $0 != photo } ?? false
                    }.map(\.id))
            }
            if !grid.isEditing, reconfigured.count > 200 {
                source.applySnapshotUsingReloadData(snapshot)
            } else {
                if !reconfigured.isEmpty { snapshot.reconfigureItems(reconfigured) }
                GalleryMotion.settle.animate {
                    self.source.apply(snapshot, animatingDifferences: true)
                }
            }
        }
        returnToAnchor()
        updateTitles()
        bar.isHidden = album != nil && months.isEmpty
        scrubber.isEnabled = !grid.isEditing && isLong
        if grid.isEditing { updateSelection() }
        viewer?.refresh(months.flatMap(\.photos))
    }

    private var isLong: Bool { months.photoCount > 80 }

    private func leaveEverything() {
        landing?.cancel()
        landing = nil
        if grid.isEditing { setSelecting(false) }
        if presentedViewController is UIActivityViewController { dismiss(animated: false) }
        guard anchor == nil, let path = topPhoto, let photo = photo(at: path),
            let frame = layout.layoutAttributesForItem(at: path)?.frame
        else { return }
        anchor = (photo.id, grid.contentOffset.y - frame.minY)
    }

    private func handleVisibility(_ event: LocalGalleryModel.VisibilityEvent) {
        reading?.cancel()
        reading = nil
        settleImmediately(commit: false)
        landing?.cancel()
        landing = nil
        if grid.isEditing { setSelecting(false) }
        if presentedViewController is UIActivityViewController { dismiss(animated: false) }
        switch event {
        case .cleared:
            viewer?.clearForVisibility()
        case .narrowed(let authorizedIDs):
            viewer?.prune(authorizedIDs: authorizedIDs)
        }
    }

    func teardown() {
        reading?.cancel()
        reading = nil
        watching.removeAll()
        settleImmediately(commit: false)
        if grid.isEditing { dragSelection.isEnabled = false }
        scrubber.isEnabled = false
        landing?.cancel()
        landing = nil
        viewer?.leave(animated: false)
        viewer = nil
        for case let cell as TileCell in grid.visibleCells {
            cell.photoView.clear()
        }
    }

    private func returnToAnchor() {
        guard !months.isEmpty, let anchor else { return }
        grid.layoutIfNeeded()
        guard let path = source.indexPath(for: anchor.id),
            let frame = layout.layoutAttributesForItem(at: path)?.frame
        else { return }
        self.anchor = nil
        let inset = grid.adjustedContentInset
        let lowest = grid.contentSize.height + inset.bottom - grid.bounds.height
        grid.contentOffset.y = max(-inset.top, min(frame.minY + anchor.offset, lowest))
    }

    private func addStatus() {
        for host in [status, notice] {
            addChild(host)
            host.view.backgroundColor = .clear
            host.didMove(toParent: self)
        }
        status.view.frame = view.bounds
        status.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(status.view, belowSubview: grid)
        grid.addSubview(notice.view)
        gallery.objectWillChange.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.showStatus() }.store(in: &watching)
        showStatus()
    }

    private func showStatus() {
        let ready = gallery.status == .ready
        status.view.isHidden = ready
        grid.isHidden = !ready
        if !ready { leaveEverything() }
        navigationItem.rightBarButtonItems?.last?.isHidden = !ready && profile != nil
        let height: CGFloat = GalleryNotice.isNeeded(gallery) ? GalleryNotice.height : 0
        notice.view.isHidden = height == 0
        guard grid.contentInset.top != height else { return }
        let atTop = grid.contentOffset.y <= -grid.adjustedContentInset.top + 1
        notice.view.frame = CGRect(
            x: 0, y: -GalleryNotice.height, width: view.bounds.width, height: GalleryNotice.height)
        grid.contentInset.top = height
        if atTop { grid.contentOffset.y = -grid.adjustedContentInset.top }
    }

    private var titleLeading: CGFloat {
        guard album == nil, bar.window != nil else { return 16 }
        return bar.convert(bar.bounds, to: view).minX
    }

    private var topPhoto: IndexPath? {
        let line = grid.contentOffset.y + grid.adjustedContentInset.top + 24
        return grid.indexPathForItem(at: CGPoint(x: grid.bounds.width / 6, y: line))
            ?? photo(near: CGPoint(x: 0, y: line))
    }

    private func updateTitles() {
        guard bar.window != nil else { return }
        guard !months.isEmpty else {
            return bar.update(docked: nil, day: nil, arriving: nil, distance: .infinity)
        }
        let dock = bar.convert(CGPoint(x: 0, y: bar.bounds.midY), to: grid).y
        let docked = layout.titleDocked(at: dock)
        let next = docked.map { $0 + 1 } ?? 0
        let arriving = months.indices.contains(next) ? next : nil
        let day = topPhoto.flatMap { $0.section == docked ? photo(at: $0) : nil }
        bar.update(
            docked: docked.map { months[$0].title }, day: day.map { Strings.shortDay($0.date) },
            arriving: arriving.map { months[$0].title },
            distance: arriving.map { layout.titleMiddle($0) - dock } ?? .infinity)
        let kind = UICollectionView.elementKindSectionHeader
        for path in grid.indexPathsForVisibleSupplementaryElements(ofKind: kind)
        where months.indices.contains(path.section) {
            let title = grid.supplementaryView(forElementKind: kind, at: path) as? MonthTitle
            title?.leading = titleLeading
            title?.label.isHidden = layout.titleMiddle(path.section) - dock < MonthBar.reach
        }
    }

    private func month(at offset: CGFloat) -> String? {
        let dock = offset + grid.adjustedContentInset.top
        return months.isEmpty ? nil : months[layout.titleDocked(at: dock + 44) ?? 0].title
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        switch pinch.state {
        case .began:
            settling.stop()
            if layout.isMorphing { finishMorph(commit: layout.progress > 0.5) }
            grid.transform = .identity
            grid.panGestureRecognizer.isEnabled = false
            commitFeedback.prepare()
        case .changed:
            guard pinch.numberOfTouches >= 2 else { return }
            morph(by: pinch)
        case .ended, .cancelled, .failed:
            grid.panGestureRecognizer.isEnabled = true
            if grid.transform != .identity {
                GalleryMotion.settle.animate { self.grid.transform = .identity }
            }
            guard let goal = layout.morphGoal else { return }
            let speed =
                pinch.state == .ended
                ? ZoomMorph.progressVelocity(
                    pinchVelocity: pinch.velocity, pinchScale: pinch.scale, goal: goal) : 0
            let commit =
                pinch.state == .ended
                && ZoomMorph.shouldCommit(progress: layout.progress, velocity: speed)
            if commit { commitFeedback.impactOccurred() }
            settle(commit: commit, velocity: speed)
        default: break
        }
    }

    private func morph(by pinch: UIPinchGestureRecognizer) {
        let more = pinch.scale < 1
        if let goal = layout.morphGoal, (goal < 1) != more { finishMorph(commit: false) }
        if !layout.isMorphing {
            guard let next = layout.style.next(moreColumns: more) else {
                return strain(pinch.scale)
            }
            grid.transform = .identity
            guard abs(pinch.scale - 1) > 0.02,
                let anchor = grid.indexPathForItem(at: pinch.location(in: grid))
                    ?? photo(near: pinch.location(in: grid))
            else { return }
            begin(next, around: anchor)
        }
        guard let goal = layout.morphGoal else { return }
        let progress = ZoomMorph.progress(forScale: pinch.scale, goal: goal)
        if progress >= 1 {
            finishMorph(commit: true)
            commitFeedback.impactOccurred()
            pinch.scale = 1
        } else {
            move(to: max(0, progress))
        }
    }

    private func move(to progress: CGFloat) {
        guard let goal = layout.morphGoal else { return }
        layout.progress = progress
        ghost?.transform = layout.leaving.translatedBy(x: 0, y: ghostTop)
        ghost?.alpha = ZoomMorph.blend(goal: goal, progress: progress).ghostAlpha
        updateTitles()
    }

    private func strain(_ scale: CGFloat) {
        let give = 1 + max(-0.5, min(scale - 1, 1)) * 0.08
        grid.transform = CGAffineTransform(scaleX: give, y: give)
    }

    private func photo(near point: CGPoint) -> IndexPath? {
        grid.visibleCells.min { first, second in
            hypot(first.center.x - point.x, first.center.y - point.y)
                < hypot(second.center.x - point.x, second.center.y - point.y)
        }.flatMap { grid.indexPath(for: $0) }
    }

    private func begin(_ style: GridStyle, around anchor: IndexPath) {
        let visible = grid.visibleCells.compactMap { $0 as? TileCell }
        var top = max(0, grid.bounds.minY)
        var bottom = min(layout.current.height, grid.bounds.maxY)
        for cell in visible {
            top = min(top, cell.frame.minY)
            bottom = max(bottom, cell.frame.maxY)
        }
        let ghost = UIView()
        ghost.backgroundColor = .systemGroupedBackground
        ghost.clipsToBounds = true
        ghost.layer.allowsGroupOpacity = true
        ghost.layer.anchorPoint = .zero
        ghost.layer.position = .zero
        ghost.bounds = CGRect(
            x: 0, y: 0, width: grid.bounds.width, height: max(0, bottom - top))
        for cell in visible where !cell.photoView.isHidden {
            let copy = UIImageView(image: cell.photoView.image)
            copy.frame = cell.photoView.convert(cell.photoView.bounds, to: grid)
                .offsetBy(dx: 0, dy: -top)
            copy.backgroundColor = cell.photoView.backgroundColor
            copy.contentMode = .scaleAspectFill
            copy.clipsToBounds = true
            copy.layer.cornerRadius = cell.photoView.radius
            copy.layer.cornerCurve = .continuous
            ghost.addSubview(copy)
        }
        let host = UIView()
        host.clipsToBounds = true
        host.isUserInteractionEnabled = false
        host.addSubview(ghost)
        let goal = CGFloat(layout.style.columns) / CGFloat(style.columns)
        if ZoomMorph.blend(goal: goal, progress: 0).oldAboveCells {
            host.layer.zPosition = 1
            grid.addSubview(host)
        } else {
            // Keep cells at default z so iOS 26's top edge effect stays on zoom in.
            view.insertSubview(host, belowSubview: grid)
        }
        ghostHost = host
        self.ghost = ghost
        ghostTop = top
        positionGhostHost()
        layout.beginMorph(to: style, around: anchor)
        move(to: 0)
    }

    private func positionGhostHost() {
        guard let ghostHost else { return }
        let barBottom = view.safeAreaInsets.top
        let height = max(0, grid.bounds.height - barBottom)
        let contentTop = grid.contentOffset.y + barBottom
        if ghostHost.superview === grid {
            let clip = CGRect(x: 0, y: contentTop, width: grid.bounds.width, height: height)
            ghostHost.frame = clip
            ghostHost.bounds = clip
        } else {
            ghostHost.frame = CGRect(
                x: 0, y: barBottom, width: view.bounds.width, height: height)
            ghostHost.bounds = CGRect(
                x: 0, y: contentTop, width: view.bounds.width, height: height)
        }
    }

    private func settle(commit: Bool, velocity: CGFloat = 0) {
        settlingToCommit = commit
        if commit {
            grid.layoutIfNeeded()
            sharpenVisibleTiles(wait: false)
        }
        settling.run(from: layout.progress, to: commit ? 1 : 0, velocity: velocity) {
            [weak self] value in
            self?.move(to: value)
        } done: { [weak self] in
            self?.finishMorph(commit: commit)
        }
    }

    private func finishMorph(commit: Bool) {
        settling.stop()
        settlingToCommit = false
        ghostHost?.removeFromSuperview()
        ghostHost = nil
        ghost = nil
        ghostTop = 0
        UIView.performWithoutAnimation {
            let shift = layout.endMorph(commit: commit)
            grid.contentOffset.y += shift
            grid.layoutIfNeeded()
        }
        sharpenVisibleTiles(wait: !commit)
        updateTitles()
        showBrowsingItems()
    }

    private func settleImmediately(commit: Bool? = nil) {
        let shouldCommit = commit ?? settlingToCommit
        settling.stop()
        if layout.isMorphing { finishMorph(commit: shouldCommit) }
        if pinch.state == .began || pinch.state == .changed {
            pinch.isEnabled = false
            pinch.isEnabled = true
        }
        grid.panGestureRecognizer.isEnabled = true
        grid.transform = .identity
    }

    private func sharpenVisibleTiles(wait: Bool) {
        for case let cell as TileCell in grid.visibleCells {
            guard let photo = grid.indexPath(for: cell).flatMap(photo(at:)) else { continue }
            cell.photoView.show(
                photo, from: gallery, pixels: pixels(for: photo), settle: true, wait: wait)
        }
    }

    private func change(to style: GridStyle) {
        let middle = CGPoint(x: grid.bounds.midX, y: grid.bounds.midY)
        guard style != layout.style, !layout.isMorphing, let anchor = photo(near: middle) else {
            return
        }
        guard !UIAccessibility.isReduceMotionEnabled else {
            return UIView.transition(with: grid, duration: 0.2, options: .transitionCrossDissolve) {
                self.layout.beginMorph(to: style, around: anchor)
                self.finishMorph(commit: true)
            }
        }
        begin(style, around: anchor)
        settle(commit: true)
    }

    private func showBrowsingItems() {
        guard !grid.isEditing else { return }
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: menu)
        more.accessibilityLabel = Strings.more
        if album == nil { more.isHidden = gallery.status != .ready }
        navigationItem.rightBarButtonItems = [profile, more].compactMap { $0 }
    }

    private var menu: UIMenu {
        let style = layout.style
        func shape(_ title: String, _ symbol: String, original: Bool) -> UIAction {
            UIAction(
                title: title, image: UIImage(systemName: symbol),
                state: style.original == original ? .on : .off
            ) { [weak self] _ in
                self?.change(to: GridStyle(columns: min(style.columns, 3), original: original))
            }
        }
        func zoom(_ title: String, _ symbol: String, more: Bool) -> UIAction {
            let next = style.next(moreColumns: more)
            return UIAction(
                title: title, image: UIImage(systemName: symbol),
                attributes: next == nil ? .disabled : []
            ) { [weak self] _ in next.map { self?.change(to: $0) } }
        }
        return UIMenu(children: [
            UIAction(title: Strings.select, image: UIImage(systemName: "checkmark.circle")) {
                [weak self] _ in self?.setSelecting(true)
            },
            UIMenu(
                options: .displayInline,
                children: [
                    shape(Strings.originalShapes, "rectangle.3.group", original: true),
                    shape(Strings.squares, "square.grid.3x3", original: false),
                ]),
            UIMenu(
                options: .displayInline,
                children: [
                    zoom(Strings.zoomIn, "plus.magnifyingglass", more: false),
                    zoom(Strings.zoomOut, "minus.magnifyingglass", more: true),
                ]),
        ])
    }

    private func setSelecting(_ selecting: Bool, first: IndexPath? = nil) {
        grid.isEditing = selecting
        dragSelection.isEnabled = selecting
        scrubber.isEnabled = !selecting && isLong
        if selecting {
            navigationItem.rightBarButtonItems = [
                UIBarButtonItem(
                    systemItem: .close,
                    primaryAction: UIAction { [weak self] _ in
                        self?.setSelecting(false)
                    })
            ]
            if let first { grid.selectItem(at: first, animated: false, scrollPosition: []) }
        } else {
            showBrowsingItems()
        }
        updateSelection()
        navigationController?.setToolbarHidden(!selecting, animated: true)
        if #available(iOS 18, *) {
            tabBarController?.setTabBarHidden(selecting, animated: true)
        } else {
            tabBarController?.tabBar.isHidden = selecting
        }
    }

    private func updateSelection() {
        guard grid.isEditing else { return bar.setStatus(nil) }
        let count = grid.indexPathsForSelectedItems?.count ?? 0
        bar.setStatus(count == 0 ? Strings.selectPhotos : Strings.selected(count))
        func item(_ symbol: String, _ label: String, _ act: @escaping ([Photo]) async -> Bool)
            -> UIBarButtonItem
        {
            let action = UIAction(image: UIImage(systemName: symbol)) { [weak self] _ in
                guard let self else { return }
                let photos = (grid.indexPathsForSelectedItems ?? []).sorted()
                    .compactMap { self.photo(at: $0) }
                toolbarItems?.forEach { $0.isEnabled = false }
                Task {
                    if await act(photos) {
                        self.setSelecting(false)
                    } else {
                        self.updateSelection()
                    }
                }
            }
            let item = UIBarButtonItem(primaryAction: action)
            item.accessibilityLabel = label
            item.isEnabled = count > 0
            return item
        }
        toolbarItems = [
            item("square.and.arrow.up", Strings.share) { [weak self, gallery] in
                await self?.share($0, from: gallery) { self?.setSelecting(false) }
                return false
            },
            .flexibleSpace(),
            item("heart", Strings.favorite) { [weak self] in
                await self?.favorite($0) ?? false
            },
            .flexibleSpace(),
            item("trash", Strings.delete) { [weak self, gallery] in
                await self?.delete($0, from: gallery) ?? false
            },
        ]
    }

    private func favorite(_ photos: [Photo]) async -> Bool {
        await setFavorite(!photos.allSatisfy(\.isFavorite), photos, in: gallery)
    }
}

extension LibraryController: UICollectionViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        positionGhostHost()
        updateTitles()
        scrubber.follow()
        landing?.follow(scrollView.contentOffset.y)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { anchor = nil }

    func collectionView(_ grid: UICollectionView, didSelectItemAt path: IndexPath) {
        if grid.isEditing { return selectionChanged() }
        guard gallery.isActive else { return }
        settleImmediately()
        grid.deselectItem(at: path, animated: false)
        guard let id = source.itemIdentifier(for: path) else { return }
        let viewer = ViewerController(
            gallery: gallery, photos: months.flatMap(\.photos), start: id, stage: self)
        self.viewer = viewer
        viewer.view.tintColor = view.tintColor
        present(viewer, animated: false) { viewer.open() }
    }

    func collectionView(_ grid: UICollectionView, didDeselectItemAt path: IndexPath) {
        if grid.isEditing { selectionChanged() }
    }

    private func selectionChanged() {
        UISelectionFeedbackGenerator().selectionChanged()
        updateSelection()
    }

    func collectionView(
        _ grid: UICollectionView, contextMenuConfigurationForItemsAt paths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard gallery.isActive, !grid.isEditing, !layout.isMorphing, let path = paths.first,
            let photo = photo(at: path)
        else { return nil }
        return UIContextMenuConfiguration(
            identifier: photo.id as NSString,
            previewProvider: { [gallery] in PhotoPreview(photo, gallery: gallery) }
        ) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: Strings.share, image: UIImage(systemName: "square.and.arrow.up")) {
                    _ in
                    guard let self else { return }
                    Task { await self.share([photo], from: self.gallery) }
                },
                UIAction(
                    title: photo.isFavorite ? Strings.unfavorite : Strings.favorite,
                    image: UIImage(systemName: photo.isFavorite ? "heart.slash" : "heart")
                ) { _ in Task { await self?.favorite([photo]) } },
                UIAction(title: Strings.select, image: UIImage(systemName: "checkmark.circle")) {
                    _ in
                    self?.setSelecting(true, first: path)
                },
                UIAction(
                    title: Strings.delete, image: UIImage(systemName: "trash"),
                    attributes: .destructive
                ) { _ in
                    guard let self else { return }
                    Task { await self.delete([photo], from: self.gallery) }
                },
            ])
        }
    }
}

private final class PhotoPreview: UIViewController {
    private let photo: Photo
    private let gallery: LocalGalleryModel

    init(_ photo: Photo, gallery: LocalGalleryModel) {
        self.photo = photo
        self.gallery = gallery
        super.init(nibName: nil, bundle: nil)
        view = PhotoView()
        preferredContentSize = CGSize(width: 1000 * photo.ratio, height: 1000)
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        (view as? PhotoView)?.show(photo, from: gallery, pixels: PhotoSize.opened(photo))
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        (view as? PhotoView)?.clear()
    }
}

extension LibraryController {
    func tile(for id: Photo.ID) -> Tile? {
        guard let path = source.indexPath(for: id),
            let frame = layout.layoutAttributesForItem(at: path)?.frame
        else { return nil }
        let clear = grid.bounds.inset(by: grid.adjustedContentInset).insetBy(dx: 0, dy: 8)
        var target = grid.contentOffset.y
        if frame.minY < clear.minY {
            target += frame.minY - clear.minY
        } else if frame.maxY > clear.maxY {
            target += min(frame.maxY - clear.maxY, frame.minY - clear.minY)
        }
        if target != grid.contentOffset.y {
            let inset = grid.adjustedContentInset
            let top = -inset.top
            let bottom = max(top, grid.contentSize.height + inset.bottom - grid.bounds.height)
            grid.contentOffset.y = max(top, min(target, bottom))
        }
        grid.layoutIfNeeded()
        return Tile(frame: grid.convert(frame, to: nil), radius: layout.style.radius)
    }

    func hide(_ id: Photo.ID?) {
        let previous = hidden
        hidden = id
        for id in [previous, id].compactMap({ $0 }) {
            guard let path = source.indexPath(for: id) else { continue }
            (grid.cellForItem(at: path) as? TileCell)?.photoView.isHidden = id == hidden
        }
    }

    func adopt(_ flight: Flight) {
        flight.origin = grid.contentOffset.y
        landing = flight
    }
}
