import EnteComponents
import EnteDeviceMedia
import EnteLocalMediaUnstable
import SwiftUI
import UIKit

struct LocalGalleryGridView: View {
    @Environment(\.entePalette) private var palette
    @ObservedObject var gallery: LocalGalleryModel
    let email: String

    private let columns = [
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: EnteSpacing.sm) {
                headerBar
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(gallery.items, id: \.sourceId) { item in
                        LocalAssetTile(gallery: gallery, asset: item)
                            .onAppear { gallery.loadMoreIfNeeded(currentItem: item) }
                    }
                }
            }
        }
        .refreshable {
            await gallery.syncNow()
        }
        .background(palette.background.ignoresSafeArea())
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Strings.signedInAs(email))
                .font(EnteTypography.mini)
                .foregroundStyle(palette.mutedText)
            HStack(spacing: EnteSpacing.sm) {
                if let sync = gallery.lastSync {
                    Text(
                        String(
                            format: "%d shown · %d albums · %@ %.0fms",
                            gallery.items.count, gallery.albums.count, sync.mode, sync.totalMs)
                    )
                    .font(EnteTypography.mini)
                    .foregroundStyle(palette.mutedText)
                } else {
                    Text("\(gallery.items.count) shown · \(gallery.albums.count) albums")
                        .font(EnteTypography.mini)
                        .foregroundStyle(palette.mutedText)
                }
                Spacer()
                if gallery.isSyncing {
                    ProgressView().scaleEffect(0.75)
                }
            }
            if let error = gallery.errorMessage {
                Text(error)
                    .font(EnteTypography.mini)
                    .foregroundStyle(palette.danger)
            }
        }
        .padding(.horizontal, EnteSpacing.md)
        .padding(.top, EnteSpacing.xs)
    }
}

private struct LocalAssetTile: View {
    let gallery: LocalGalleryModel
    let asset: VisibleAsset
    @State private var image: UIImage?
    @State private var isCloudOnlyThumb = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.width)
                        .clipped()
                } else {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.15))
                        .overlay {
                            if isCloudOnlyThumb {
                                Image(systemName: "icloud")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                }
                if asset.mediaType == .video, let ms = asset.durationMs {
                    Text(formatDuration(ms: ms))
                        .font(.caption2.monospacedDigit())
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(.white)
                        .padding(4)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .task(id: "\(asset.sourceId)-\(asset.visibilityEpoch)-\(asset.revisionStamp ?? "")") {
            guard !Task.isCancelled else { return }
            image = nil
            isCloudOnlyThumb = false
            guard case .photoKit(let localId) = asset.locator, gallery.isAssetStillVisible(asset)
            else { return }
            let target = CGSize(width: 250, height: 250)
            if let stamp = asset.revisionStamp,
                let cached = gallery.library.thumbnails.cachedThumbnail(
                    localIdentifier: localId,
                    revisionStamp: stamp,
                    targetPixelSize: target,
                    contentMode: .aspectFill
                )
            {
                image = cached
                return
            }
            do {
                let res = try await gallery.library.thumbnails.loadThumbnail(
                    localIdentifier: localId,
                    revisionStamp: asset.revisionStamp,
                    targetPixelSize: target,
                    contentMode: .aspectFill,
                    networkPolicy: .localOnly
                )
                guard !Task.isCancelled, gallery.isAssetStillVisible(asset) else { return }
                image = res.image
            } catch {
                guard !Task.isCancelled else { return }
                if case DeviceMediaError.networkRequired = error { isCloudOnlyThumb = true }
            }
        }
    }

    private func formatDuration(ms: Int64) -> String {
        let totalSeconds = max(0, Int(ms / 1_000))
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }
}
