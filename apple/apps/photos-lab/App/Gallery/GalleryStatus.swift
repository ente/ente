import EnteComponents
import SwiftUI

struct GalleryStatusPage: View {
    @Environment(\.entePalette) private var palette
    @ObservedObject var gallery: LocalGalleryModel
    let presenter: @MainActor () -> UIViewController?

    var body: some View {
        Group {
            switch gallery.status {
            case .ask:
                page(Strings.askTitle, Strings.askMessage, Strings.continueLabel) {
                    await gallery.requestAccess()
                }
            case .denied:
                page(Strings.accessOffTitle, Strings.accessOffMessage, Strings.openSettings) {
                    await gallery.openSettings()
                }
            case .restricted:
                page(Strings.accessOffTitle, Strings.restrictedMessage)
            case .nothingSelected:
                page(Strings.nothingSelectedTitle, Strings.askMessage, Strings.selectPhotos) {
                    await gallery.selectMore(from: presenter())
                }
            case .empty:
                page(Strings.noPhotosTitle, Strings.noPhotosMessage)
            case .failed:
                page(Strings.galleryFailedTitle, Strings.galleryFailedMessage, Strings.tryAgain) {
                    gallery.refresh()
                }
            case .reading:
                VStack(spacing: EnteSpacing.md) {
                    ProgressView()
                    if let found = gallery.found {
                        Text(Strings.finding(found)).foregroundStyle(palette.mutedText)
                    }
                }
            case .ready:
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Mosaic().padding(.horizontal, 2.5).ignoresSafeArea(edges: .bottom) }
        .background(palette.background.ignoresSafeArea())
    }

    private func page(
        _ title: String, _ message: String, _ action: String? = nil,
        act: @escaping () async -> Void = {}
    ) -> some View {
        IllustratedPage(title, message: message, alignment: .bottom) {
            Image("Ducky").resizable().scaledToFit()
        } actions: {
            if let action {
                ActionButton(action) { Task { await act() } }.padding(.top, EnteSpacing.sm)
            }
        } footer: {
            EmptyView()
        }
        .padding(.bottom, EnteSpacing.xl)
    }
}

struct GalleryNotice: View {
    static let height: CGFloat = 60
    @Environment(\.entePalette) private var palette
    @ObservedObject var gallery: LocalGalleryModel
    let presenter: @MainActor () -> UIViewController?

    @MainActor static func isNeeded(_ gallery: LocalGalleryModel) -> Bool {
        gallery.status == .ready && (gallery.access == .limited || gallery.found != nil)
    }

    var body: some View {
        HStack(spacing: EnteSpacing.sm) {
            if gallery.access == .limited {
                Text(Strings.showingSelected)
                Spacer(minLength: EnteSpacing.sm)
                Menu {
                    Button {
                        Task { await gallery.selectMore(from: presenter()) }
                    } label: {
                        Label(Strings.selectMore, systemImage: "photo.on.rectangle.angled")
                    }
                    Button {
                        Task { await gallery.openSettings() }
                    } label: {
                        Label(Strings.allowAll, systemImage: "gear")
                    }
                } label: {
                    Text(Strings.manage).font(EnteTypography.bodyBold)
                        .foregroundStyle(palette.primary)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
            } else if let found = gallery.found {
                ProgressView().controlSize(.small)
                Text(Strings.finding(found)).monospacedDigit()
                Spacer(minLength: 0)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .foregroundStyle(palette.mutedText)
        .padding(.horizontal, EnteSpacing.lg)
        .frame(height: 48)
        .background(palette.surface, in: Capsule())
        .padding(.horizontal, EnteSpacing.sm)
        .frame(height: Self.height)
    }
}
