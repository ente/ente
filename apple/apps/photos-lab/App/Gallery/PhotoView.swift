import EnteDeviceMedia
import SwiftUI
import UIKit

final class PhotoView: UIImageView {
    private var loading: Task<Void, Never>?
    private(set) var photo: Photo?
    private var loaded = 0
    private var target = 0
    private var wait = true
    private var pausing = false
    private let cloud = UIImageView(image: UIImage(systemName: "icloud"))

    init() {
        super.init(frame: .zero)
        contentMode = .scaleAspectFill
        clipsToBounds = true
        layer.cornerCurve = .continuous
        cloud.tintColor = .secondaryLabel
        cloud.contentMode = .center
        cloud.isHidden = true
        cloud.frame = bounds
        cloud.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(cloud)
    }

    required init?(coder: NSCoder) { nil }

    var radius: CGFloat {
        get { layer.cornerRadius }
        set { layer.cornerRadius = newValue }
    }

    func show(
        _ photo: Photo, from gallery: LocalGalleryModel, pixels: Int, settle: Bool = false,
        wait: Bool = true
    ) {
        gallery.register(self)
        guard gallery.isActive else { return clear() }
        let same = photo.id == self.photo?.id && photo.epoch == self.photo?.epoch
        if let current = self.photo, photo.isContentEquivalent(to: current) {
            let revisionChanged = photo.revision != current.revision
            self.photo = photo
            let want = max(target, pixels)
            guard want > loaded || (revisionChanged && loading != nil) else { return }
            self.wait = self.wait && wait
            let wake = (!wait && pausing) || (revisionChanged && loading != nil)
            guard pixels > target || loading == nil || wake else { return }
            target = want
            if wake {
                loading?.cancel()
                loading = nil
                pausing = false
            } else if loading != nil {
                return
            }
        } else {
            let old = same ? image : nil
            clear()
            self.photo = photo
            target = pixels
            self.wait = wait
            let known = gallery.inMemory(photo)
            loaded = known?.pixels ?? 0
            image = loaded > 0 ? known?.image : old ?? known?.image
            guard loaded < target else { return }
        }
        loading = Task { [weak self] in
            await self?.load(photo, from: gallery, settle: settle)
            guard !Task.isCancelled, let self else { return }
            loading = nil
            target = loaded
        }
    }

    private func load(_ photo: Photo, from gallery: LocalGalleryModel, settle: Bool) async {
        var plan = PhotoLoad(
            loaded: loaded, target: target, opened: PhotoSize.opened(photo), settle: settle,
            wait: wait)
        while true {
            plan.target = target
            plan.wait = wait
            guard var step = plan.next(showing: image != nil) else { return }
            if step.pause > 0 {
                pausing = true
                try? await Task.sleep(for: .milliseconds(step.pause))
                guard !Task.isCancelled else { return }
                pausing = false
                plan.target = target
                plan.wait = wait
                guard let now = plan.next(showing: image != nil) else { return }
                step = now
            }
            do {
                let found = try await gallery.image(
                    photo, pixels: step.pixels, network: step.network, first: !settle)
                guard !Task.isCancelled else { return }
                guard let found else { return clear() }
                if !found.isDegraded || loaded == 0 { develop(found.image) }
                let goesOn = plan.took(step, found.isDegraded ? .standIn : .sharp)
                loaded = plan.loaded
                if !found.isDegraded { cloud.isHidden = true }
                if !goesOn { return }
            } catch DeviceMediaError.networkRequired where !step.network {
                _ = plan.took(step, .notOnDevice)
            } catch DeviceMediaError.networkRequired, DeviceMediaError.cloudNetworkUnavailable {
                if !Task.isCancelled { cloud.isHidden = image != nil }
                return
            } catch DeviceMediaError.notVisible, DeviceMediaError.permissionDenied {
                if !Task.isCancelled { clear() }
                return
            } catch is CancellationError, DeviceMediaError.cancelled {
                if !Task.isCancelled, photo.epoch != gallery.currentEpoch { clear() }
                return
            } catch {
                return
            }
        }
    }

    func borrow(_ image: UIImage?, for photo: Photo?, from gallery: LocalGalleryModel) {
        gallery.register(self)
        clear()
        guard gallery.isActive else { return }
        self.photo = photo
        self.image = image
    }

    private func develop(_ loaded: UIImage) {
        let fades = image == nil
        image = loaded
        guard fades else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.28
        layer.add(fade, forKey: "develop")
    }

    func clear() {
        loading?.cancel()
        loading = nil
        layer.removeAnimation(forKey: "develop")
        photo = nil
        loaded = 0
        target = 0
        wait = true
        pausing = false
        image = nil
        cloud.isHidden = true
    }
}

@MainActor final class PhotoHandle: ObservableObject {
    fileprivate(set) weak var view: UIView?
}

struct PhotoImage: UIViewRepresentable {
    let photo: Photo
    let gallery: LocalGalleryModel
    let handle: PhotoHandle

    func makeUIView(context: Context) -> PhotoView {
        let view = PhotoView()
        view.backgroundColor = .systemGray5
        handle.view = view
        return view
    }

    func updateUIView(_ view: PhotoView, context: Context) {
        view.show(photo, from: gallery, pixels: 480, settle: true)
    }

    static func dismantleUIView(_ view: PhotoView, coordinator: ()) {
        view.clear()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PhotoView, context: Context) -> CGSize?
    {
        proposal.replacingUnspecifiedDimensions()
    }
}
