import EnteComponents
import EnteDeviceMedia
import SwiftUI

struct LocalGallery: View {
    @Environment(\.entePalette) private var palette
    @ObservedObject var gallery: LocalGalleryModel
    @State private var columns = 3

    var body: some View {
        Group {
            if gallery.photos.isEmpty {
                status
            } else {
                VStack(spacing: 0) {
                    if gallery.access == .limited {
                        HStack {
                            Text(Strings.showingSelected).foregroundStyle(palette.mutedText)
                            Spacer()
                            Button(Strings.selectPhotos, action: selectPhotos)
                        }
                        .font(.subheadline)
                        .padding(.horizontal, EnteSpacing.lg)
                        .frame(minHeight: 44)
                    }
                    grid.id(gallery.revision)
                }
                .toolbar {
                    PlainToolbarItem(placement: .navigationBarTrailing) {
                        Menu {
                            Picker(Strings.gridSize, selection: $columns) {
                                Text(Strings.largeTiles).tag(3)
                                Text(Strings.mediumTiles).tag(5)
                                Text(Strings.smallTiles).tag(8)
                            }
                        } label: {
                            Image(systemName: "square.grid.3x3")
                                .frame(width: 44, height: 44)
                                .glassCircle()
                        }
                        .accessibilityLabel(Strings.gridSize)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: columns),
                spacing: 2
            ) {
                ForEach(gallery.photos) { photo in
                    Button {
                        gallery.selection = photo
                    } label: {
                        Rectangle()
                            .fill(palette.surface)
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                GalleryImage(
                                    photo: photo, loader: gallery.library.thumbnails,
                                    pixels: PhotoSize.tile(columns: columns)
                                )
                                .id(photo.revision)
                            }
                            .clipped()
                            .overlay(alignment: .bottom) {
                                HStack {
                                    if photo.isFavorite { Image(systemName: "heart.fill") }
                                    Spacer()
                                    if let duration = photo.videoDuration {
                                        Text(duration.formatted(.time(pattern: .minuteSecond)))
                                    }
                                }
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .shadow(radius: 2)
                                .padding(5)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(photo.videoDuration == nil ? Strings.photo : Strings.video)
                    .accessibilityValue(photo.date?.formatted() ?? "")
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch gallery.access {
        case .notDetermined:
            page(Strings.askTitle, Strings.askMessage, Strings.continueLabel) {
                Task {
                    _ = await gallery.library.permissions.requestReadWritePermission()
                    gallery.refresh()
                }
            }
        case .denied:
            page(Strings.accessOffTitle, Strings.accessOffMessage, Strings.openSettings) {
                Task { _ = await gallery.library.permissions.openAppSettings() }
            }
        case .restricted:
            page(Strings.accessOffTitle, Strings.restrictedMessage)
        case .limited, .full:
            if gallery.loading {
                ProgressView()
            } else if gallery.failed {
                page(
                    Strings.galleryFailedTitle, Strings.unavailable, Strings.tryAgain,
                    gallery.refresh)
            } else if gallery.access == .limited {
                page(
                    Strings.nothingSelectedTitle, Strings.askMessage, Strings.selectPhotos,
                    selectPhotos)
            } else {
                page(Strings.noPhotosTitle, Strings.noPhotosMessage)
            }
        }
    }

    private func page(
        _ title: String, _ message: String, _ button: String? = nil,
        _ action: @escaping () -> Void = {}
    ) -> some View {
        IllustratedPage(title, message: message, alignment: .bottom) {
            Image("Ducky").resizable().scaledToFit()
        } actions: {
            if let button { ActionButton(button, action: action) }
        } footer: {
            EmptyView()
        }
        .padding(.bottom, EnteSpacing.xl)
        .background { Mosaic().padding(.horizontal, 2.5).ignoresSafeArea(edges: .bottom) }
    }

    private func selectPhotos() {
        let scene =
            UIApplication.shared.connectedScenes
            .first { $0.activationState == .foregroundActive } as? UIWindowScene
        guard let presenter = scene?.keyWindow?.rootViewController else { return }
        Task {
            _ = await gallery.library.permissions.presentLimitedLibraryPicker(from: presenter)
            gallery.refresh()
        }
    }
}
