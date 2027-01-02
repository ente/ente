import EnteComponents
import SwiftUI

struct CollectionsView: View {
    @Environment(\.entePalette) private var palette
    @ObservedObject var gallery: LocalGalleryModel
    @State private var failed = false
    let presenter: @MainActor () -> UIViewController?
    let open: (Album, UIView?) -> Void

    var body: some View {
        Group {
            if gallery.status == .ready {
                if failed {
                    Button(Strings.tryAgain) { Task { await load() } }
                } else if let collections = gallery.collections {
                    albums(collections)
                } else {
                    ProgressView()
                }
            } else {
                GalleryStatusPage(gallery: gallery, presenter: presenter)
            }
        }
        .navigationTitle(Strings.collections)
        .task(id: gallery.loading ? nil : gallery.syncGeneration) { await load() }
    }

    private func load() async {
        failed = false
        do {
            try await gallery.loadCollections()
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    private func albums(_ collections: GalleryCollections) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: EnteSpacing.xl) {
                if GalleryNotice.isNeeded(gallery) {
                    GalleryNotice(gallery: gallery, presenter: presenter)
                        .padding(.horizontal, -EnteSpacing.sm)
                }
                if collections.albums.isEmpty && collections.kinds.isEmpty && !gallery.loading {
                    Text(Strings.noCollections)
                        .foregroundStyle(palette.mutedText)
                        .frame(maxWidth: .infinity)
                }
                if !collections.albums.isEmpty {
                    LazyVGrid(
                        columns: [
                            GridItem(spacing: EnteSpacing.lg, alignment: .top),
                            GridItem(alignment: .top),
                        ], spacing: 24
                    ) {
                        ForEach(collections.albums) {
                            AlbumPile(album: $0, gallery: gallery, open: open)
                        }
                    }
                }
                if !collections.kinds.isEmpty {
                    Text(Strings.mediaTypes)
                        .font(.system(.title2, design: .rounded, weight: .heavy))
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, collections.albums.isEmpty ? 0 : EnteSpacing.sm)
                    MenuGroup {
                        ForEach(collections.kinds) { kind in
                            if kind != collections.kinds.first {
                                EnteDivider().padding(.leading, 58)
                            }
                            KindRow(album: kind) { open(kind, nil) }
                        }
                    }
                }
            }
            .padding(EnteSpacing.lg)
        }
        .hardTopEdge()
        .background { Doodle() }
    }
}

private struct KindRow: View {
    @Environment(\.entePalette) private var palette
    let album: Album
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack {
                if case .kind(let kind) = album.filter {
                    TileLabel(album.title, symbol: kind.symbol, color: kind.color)
                }
                Spacer()
                Text(album.count, format: .number).foregroundStyle(palette.mutedText)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(.tertiaryLabel)).accessibilityHidden(true)
            }
            .padding(.horizontal, EnteSpacing.md)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

private struct AlbumPile: View {
    @StateObject private var handle = PhotoHandle()
    let album: Album
    let gallery: LocalGalleryModel
    let open: (Album, UIView?) -> Void

    var body: some View {
        Button {
            open(album, handle.view)
        } label: {
            PileLabel(album: album, gallery: gallery, handle: handle)
        }
        .buttonStyle(PileStyle())
        .accessibilityElement(children: .combine)
    }
}

private struct PileLabel: View {
    @Environment(\.isPileLifted) private var lifted
    @Environment(\.entePalette) private var palette
    let album: Album
    let gallery: LocalGalleryModel
    let handle: PhotoHandle

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                if album.count > 2 {
                    loose(0.16, turn: lifted ? 15 : 8, shift: lifted ? 22 : 14)
                }
                if album.count > 1 {
                    loose(0.34, turn: lifted ? -14 : -7, shift: lifted ? -20 : -12)
                }
                Group {
                    if let cover = album.cover {
                        PhotoImage(photo: cover, gallery: gallery, handle: handle)
                    } else {
                        palette.fill
                    }
                }
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
            .padding(.top, 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(album.title).font(.headline).foregroundStyle(palette.text).lineLimit(2)
                Text(Strings.photos(album.count)).font(.subheadline)
                    .foregroundStyle(palette.mutedText)
            }
            .multilineTextAlignment(.leading)
        }
    }

    private func loose(_ shade: Double, turn: Double, shift: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(palette.primary.opacity(shade))
            .background(
                palette.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .aspectRatio(1, contentMode: .fit)
            .scaleEffect(0.86)
            .rotationEffect(.degrees(turn))
            .offset(x: shift, y: lifted ? -20 : -15)
    }
}

private struct PileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.isPileLifted, configuration.isPressed)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(GalleryMotion.lively.animation, value: configuration.isPressed)
    }
}

private struct PileLiftedKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    fileprivate var isPileLifted: Bool {
        get { self[PileLiftedKey.self] }
        set { self[PileLiftedKey.self] = newValue }
    }
}

extension MediaKind {
    fileprivate var symbol: String {
        switch self {
        case .favorite: "heart.fill"
        case .video: "video.fill"
        case .livePhoto: "livephoto"
        case .portrait: "cube.fill"
        case .panorama: "pano.fill"
        case .slowMotion: "slowmo"
        case .timeLapse: "timelapse"
        case .cinematic: "camera.aperture"
        case .burst: "square.stack.3d.down.right.fill"
        case .screenshot: "camera.viewfinder"
        case .screenRecording: "record.circle"
        case .animated: "square.stack.3d.forward.dottedline.fill"
        }
    }

    fileprivate var color: Color {
        switch self {
        case .favorite: .pink
        case .video, .slowMotion, .timeLapse, .cinematic: .blue
        case .screenshot, .screenRecording: .gray
        default: .orange
        }
    }
}

extension View {
    @ViewBuilder
    fileprivate func hardTopEdge() -> some View {
        if #available(iOS 26, *) {
            scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            self
        }
    }
}
