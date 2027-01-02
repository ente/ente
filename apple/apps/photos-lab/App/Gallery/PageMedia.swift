import AVFoundation
import EnteDeviceMedia
import ImageIO
import PhotosUI
import UIKit

@MainActor final class PageMedia {
    enum Kind {
        case video
        case livePhoto
        case animated
    }

    private(set) var content: ViewerContent<Photo.ID>
    let kind: Kind
    private(set) var failure: String?
    private(set) var view: UIView?
    private(set) var player: AVPlayer?
    private var loading: Task<Void, Never>?
    private var stopped = false
    private var playedHint = false

    init?(_ photo: Photo) {
        if photo.media == .video {
            kind = .video
        } else if photo.media == .livePhoto {
            kind = .livePhoto
        } else if photo.mark == .animated {
            kind = .animated
        } else {
            return nil
        }
        content = photo.viewerContent
    }

    func load(
        _ photo: Photo, from gallery: LocalGalleryModel,
        finished: @escaping @MainActor () -> Void
    ) {
        loading = Task { [weak self, kind] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !stopped else { return }
            do {
                switch kind {
                case .video:
                    guard let video = try await gallery.video(photo), !stopped else { return }
                    show(video)
                case .livePhoto:
                    guard let live = try await gallery.livePhoto(photo), !stopped else { return }
                    show(live)
                case .animated:
                    guard UIAccessibility.isVideoAutoplayEnabled,
                        let data = try await gallery.imageData(photo), !stopped
                    else { return }
                    animate(data)
                }
            } catch {
                guard !stopped else { return }
                guard let message = Self.failureMessage(for: error, kind: kind) else { return }
                failure = message
            }
            finished()
        }
    }

    private static func failureMessage(for error: any Error, kind: Kind) -> String? {
        if error is CancellationError { return nil }
        if let mediaError = error as? DeviceMediaError {
            switch mediaError {
            case .cancelled, .notVisible, .permissionDenied:
                return nil
            default:
                break
            }
        }
        switch kind {
        case .video: return Strings.couldNotLoadVideo
        case .livePhoto: return Strings.couldNotLoadLivePhoto
        case .animated: return Strings.couldNotLoadAnimation
        }
    }

    private func show(_ video: ViewerVideoAsset) {
        let item = AVPlayerItem(asset: video.avAsset)
        item.audioMix = video.audioMix
        let player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        let screen = PlayerView()
        screen.player = player
        self.player = player
        view = screen
        if UIAccessibility.isVideoAutoplayEnabled { player.play() }
    }

    private func show(_ live: ViewerLivePhoto) {
        let still = PHLivePhotoView()
        still.livePhoto = live.livePhoto
        still.contentMode = .scaleAspectFill
        view = still
    }

    private func animate(_ data: Data) {
        guard UIAccessibility.isVideoAutoplayEnabled else { return }
        let screen = UIImageView()
        screen.contentMode = .scaleAspectFill
        screen.clipsToBounds = true
        let status = CGAnimateImageDataWithBlock(data as CFData, nil) {
            [weak self, weak screen] _, frame, stop in
            MainActor.assumeIsolated {
                if let self, !self.stopped, let screen {
                    screen.image = UIImage(cgImage: frame)
                } else {
                    stop.pointee = true
                }
            }
        }
        if status == 0 { view = screen }
    }

    func cover(_ photoView: PhotoView, gestureHost: UIView?) {
        guard let view else { return }
        if view.superview !== photoView {
            view.frame = photoView.bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            photoView.addSubview(view)
        }
        if let live = view as? PHLivePhotoView {
            let gesture = live.playbackGestureRecognizer
            if gesture.view !== gestureHost {
                gesture.view?.removeGestureRecognizer(gesture)
                gestureHost?.addGestureRecognizer(gesture)
            }
            if !playedHint, gestureHost != nil, UIAccessibility.isVideoAutoplayEnabled {
                playedHint = true
                live.startPlayback(with: .hint)
            }
        }
    }

    func adopt(_ content: ViewerContent<Photo.ID>) {
        self.content = content
    }

    func stop() {
        stopped = true
        loading?.cancel()
        loading = nil
        player?.pause()
        if let live = view as? PHLivePhotoView {
            live.stopPlayback()
            live.playbackGestureRecognizer.view?.removeGestureRecognizer(
                live.playbackGestureRecognizer)
        }
        view?.removeFromSuperview()
        view = nil
        player = nil
    }
}

private final class PlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var player: AVPlayer? {
        get { (layer as? AVPlayerLayer)?.player }
        set {
            (layer as? AVPlayerLayer)?.player = newValue
            (layer as? AVPlayerLayer)?.videoGravity = .resizeAspectFill
        }
    }
}

final class VideoBar: UIView {
    private let button = UIButton(type: .system)
    private let slider = UISlider()
    private let clock = UILabel()
    private var player: AVPlayer?
    private var ticking: Any?
    private var watching: NSKeyValueObservation?
    private var resumes = false

    init() {
        super.init(frame: .zero)
        button.addAction(UIAction { [weak self] _ in self?.toggle() }, for: .primaryActionTriggered)
        slider.minimumTrackTintColor = .white
        slider.maximumTrackTintColor = .white.withAlphaComponent(0.28)
        let thumb = UIImage(
            systemName: "circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13)
        )?
        .withTintColor(.white, renderingMode: .alwaysOriginal)
        slider.setThumbImage(thumb, for: .normal)
        slider.accessibilityLabel = Strings.position
        slider.addAction(UIAction { [weak self] _ in self?.grab() }, for: .touchDown)
        slider.addAction(UIAction { [weak self] _ in self?.seek() }, for: .valueChanged)
        slider.addAction(
            UIAction { [weak self] _ in self?.letGo() },
            for: [.touchUpInside, .touchUpOutside, .touchCancel])
        clock.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        clock.textColor = .white
        clock.textAlignment = .right
        button.tintColor = .white
        for control: UIView in [button, slider, clock] {
            control.layer.shadowOpacity = 0.6
            control.layer.shadowRadius = 4
            control.layer.shadowOffset = .zero
            addSubview(control)
        }
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        button.frame = CGRect(x: 10, y: 0, width: 44, height: bounds.height)
        clock.frame = CGRect(x: bounds.width - 70, y: 0, width: 54, height: bounds.height)
        slider.frame = CGRect(
            x: 58, y: 0, width: max(0, bounds.width - 58 - 78), height: bounds.height)
    }

    func control(_ player: AVPlayer?) {
        guard self.player !== player else { return }
        if let ticking { self.player?.removeTimeObserver(ticking) }
        ticking = nil
        watching = nil
        self.player = player
        isHidden = player == nil
        slider.value = 0
        clock.text = nil
        slider.accessibilityValue = nil
        guard let player else { return }
        watching = player.observe(\.timeControlStatus, options: .initial) { [weak self] _, _ in
            Task { @MainActor in self?.showState() }
        }
        ticking = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.follow() } }
        follow()
    }

    private var length: Double {
        let seconds = player?.currentItem?.duration.seconds ?? 0
        return seconds.isFinite ? seconds : 0
    }

    private func showState() {
        let playing = player?.timeControlStatus != .paused
        button.setImage(UIImage(systemName: playing ? "pause.fill" : "play.fill"), for: .normal)
        button.accessibilityLabel = playing ? Strings.pause : Strings.play
    }

    private func follow() {
        guard let now = player?.currentTime().seconds, length > 0 else { return }
        if !slider.isTracking { slider.value = Float(now / length) }
        clock.text = Duration.seconds(max(0, length - now)).clock
        slider.accessibilityValue = clock.text
    }

    private func toggle() {
        guard let player else { return }
        if player.timeControlStatus != .paused { return player.pause() }
        if slider.value > 0.995 { player.seek(to: .zero) }
        player.play()
    }

    private func grab() {
        resumes = player?.timeControlStatus != .paused
        player?.pause()
    }

    private func seek() {
        let time = CMTime(seconds: Double(slider.value) * length, preferredTimescale: 600)
        player?.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func letGo() { if resumes { player?.play() } }
}
