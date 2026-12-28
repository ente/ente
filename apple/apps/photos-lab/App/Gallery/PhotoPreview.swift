import AVKit
import EnteDeviceMedia
import SwiftUI

struct PhotoPreview: View {
    @ObservedObject var gallery: LocalGalleryModel
    let photo: Photo
    @State private var play = false
    @State private var player: AVPlayer?
    @State private var error: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let player {
                VideoPlayer(player: player).onDisappear { player.pause() }
            } else {
                GalleryImage(
                    photo: photo, loader: gallery.library.thumbnails,
                    pixels: PhotoSize.opened, opened: true
                )
                if photo.videoDuration != nil {
                    if play {
                        ProgressView()
                    } else {
                        Button {
                            play = true
                        } label: {
                            Image(systemName: "play.circle.fill").font(.system(size: 56))
                                .shadow(radius: 4)
                        }
                        .accessibilityLabel(Strings.playVideo)
                    }
                }
            }
        }
        .safeAreaInset(edge: .top) {
            HStack {
                Button {
                    gallery.selection = nil
                } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .accessibilityLabel(Strings.close)
                Spacer()
                if let date = photo.date {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline.weight(.medium))
                }
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }.padding(.horizontal, 8)
        }
        .safeAreaInset(edge: .bottom) {
            if let error { Text(error).font(.footnote) }
            if let index = gallery.photos.firstIndex(where: { $0.id == photo.id }) {
                HStack {
                    arrow(Strings.previousPhoto, icon: "chevron.left", index: index - 1)
                    Spacer()
                    Text("\(index + 1) / \(gallery.photos.count)").monospacedDigit()
                    Spacer()
                    arrow(Strings.nextPhoto, icon: "chevron.right", index: index + 1)
                }
                .font(.subheadline)
                .padding(.horizontal)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .tint(.white)
        .accessibilityAction(.escape) { gallery.selection = nil }
        .simultaneousGesture(
            DragGesture(minimumDistance: 50).onEnded { value in
                guard player == nil else { return }
                let delta = value.translation
                if abs(delta.width) > abs(delta.height) {
                    guard let index = gallery.photos.firstIndex(where: { $0.id == photo.id }) else {
                        return
                    }
                    show(index + (delta.width < 0 ? 1 : -1))
                } else if delta.height > 0 {
                    gallery.selection = nil
                }
            }
        )
        .task(id: play) {
            guard play else { return }
            error = nil
            do {
                let video = try await gallery.library.thumbnails.loadViewerVideo(
                    localIdentifier: photo.id)
                try Task.checkCancellation()
                let item = AVPlayerItem(asset: video.avAsset)
                item.audioMix = video.audioMix
                let player = AVPlayer(playerItem: item)
                self.player = player
                player.play()
            } catch {
                guard !Task.isCancelled else { return }
                self.error = Strings.unavailable
                play = false
            }
        }
    }

    private func arrow(_ label: String, icon: String, index: Int) -> some View {
        Button {
            show(index)
        } label: {
            Image(systemName: icon).frame(width: 44, height: 44)
        }
        .accessibilityLabel(label)
        .disabled(!gallery.photos.indices.contains(index))
    }

    private func show(_ index: Int) {
        guard gallery.photos.indices.contains(index) else { return }
        gallery.selection = gallery.photos[index]
    }
}
