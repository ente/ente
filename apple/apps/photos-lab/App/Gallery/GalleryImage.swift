import EnteDeviceMedia
import SwiftUI

enum PhotoSize {
    static let onDevice = 240
    static let opened = 1200
    static let candidates = [opened, 480, onDevice, 160]

    static func tile(columns: Int) -> Int {
        columns >= 8 ? 160 : columns >= 5 ? onDevice : 480
    }
}

struct GalleryImage: View {
    let photo: Photo
    let loader: ThumbnailAndViewerLoader
    let pixels: Int
    var opened = false

    @State private var image: UIImage?
    @State private var failed = false
    @State private var cloud = false

    private var mode: ThumbnailContentMode { opened ? .aspectFit : .aspectFill }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: opened ? .fit : .fill)
            } else if failed || cloud {
                Image(systemName: cloud ? "icloud" : "exclamationmark.triangle")
                    .accessibilityLabel(cloud ? Strings.cloudUnavailable : Strings.unavailable)
            } else if opened {
                ProgressView().tint(.white)
            }
        }
        .task(id: pixels) { await load() }
        .onDisappear { image = nil }
    }

    private func load() async {
        for attempt in 0..<3 {
            let cached = loader.bestCachedThumbnail(
                localIdentifier: photo.id, revisionStamp: photo.revision,
                candidatePixelSizes: PhotoSize.candidates, contentMode: mode)
            if let cached { image = cached.image }
            failed = false
            cloud = false
            let loaded = cached?.pixelSize ?? 0
            guard loaded < pixels else { return }
            let local = min(pixels, PhotoSize.onDevice)
            do {
                if loaded < local {
                    let sharp = try await display(local, .localOnly)
                    if sharp && local == pixels { return }
                }
                guard opened || pixels > PhotoSize.onDevice || image == nil else { return }
                if !opened { try await Task.sleep(for: .milliseconds(250)) }
                _ = try await display(pixels, .allowNetwork())
                return
            } catch is CancellationError, DeviceMediaError.cancelled {
                guard !Task.isCancelled, attempt < 2 else { return }
                continue
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
                return
            }
        }
    }

    private func display(_ size: Int, _ policy: MediaNetworkPolicy) async throws -> Bool {
        do {
            let result = try await loader.loadThumbnail(
                localIdentifier: photo.id, revisionStamp: photo.revision,
                targetPixelSize: CGSize(width: size, height: size),
                contentMode: mode, networkPolicy: policy)
            try Task.checkCancellation()
            if image == nil || !result.isDegraded { image = result.image }
            cloud = false
            return !result.isDegraded
        } catch DeviceMediaError.networkRequired, DeviceMediaError.cloudNetworkUnavailable {
            try Task.checkCancellation()
            cloud = true
            return false
        }
    }
}
