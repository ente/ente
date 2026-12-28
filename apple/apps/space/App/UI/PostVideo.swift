import AVFoundation
import SwiftUI

enum SpaceVideos {
    private static let folder = URL.temporaryDirectory.appending(path: "videos")

    static func newFile(_ type: String = "mp4") throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: UUID().uuidString).appendingPathExtension(type)
    }

    static func hasSound(_ file: URL) async -> Bool {
        (try? await AVURLAsset(url: file).loadTracks(withMediaType: .audio))?.isEmpty == false
    }

    static func useSound(_ isOn: Bool) {
        try? AVAudioSession.sharedInstance().setCategory(isOn ? .playback : .ambient)
    }

    static func endSound() {
        try? AVAudioSession.sharedInstance().setActive(
            false, options: .notifyOthersOnDeactivation)
    }

    static func removeAll() { try? FileManager.default.removeItem(at: folder) }
}

@MainActor
@Observable
final class PostVideo {
    private(set) var player: AVPlayer?
    private(set) var isLoading = false
    private(set) var isMuted = true
    private(set) var hasSound = false
    @ObservationIgnored private var file: URL?
    @ObservationIgnored private var visit = 0

    func play(_ picture: String, from model: SpaceModel) async {
        if file == nil {
            isLoading = true
            let started = visit
            let saved = await model.saveVideo(picture)
            let hasSound = if let saved { await SpaceVideos.hasSound(saved) } else { false }
            guard started == visit else {
                if let saved { try? FileManager.default.removeItem(at: saved) }
                return
            }
            isLoading = false
            self.hasSound = hasSound
            file = saved
        }
        guard let file else { return }
        isMuted = true
        SpaceVideos.useSound(false)
        let player = AVPlayer(url: file)
        player.isMuted = true
        player.play()
        self.player = player
    }

    func toggleSound() {
        guard hasSound else { return }
        isMuted.toggle()
        SpaceVideos.useSound(!isMuted)
        player?.isMuted = isMuted
    }

    func finish() {
        guard let player else { return }
        player.pause()
        self.player = nil
        SpaceVideos.endSound()
    }

    func close() {
        visit += 1
        isLoading = false
        finish()
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
    }
}

struct VideoLayer: UIViewRepresentable {
    final class Screen: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }

    let player: AVPlayer

    func makeUIView(context: Context) -> Screen {
        let screen = Screen()
        screen.isUserInteractionEnabled = false
        (screen.layer as? AVPlayerLayer)?.videoGravity = .resizeAspectFill
        return screen
    }

    func updateUIView(_ screen: Screen, context: Context) {
        (screen.layer as? AVPlayerLayer)?.player = player
    }
}
