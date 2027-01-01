import EnteComponents
import SwiftUI
import UIKit

struct GalleryShell: UIViewControllerRepresentable {
    @Environment(\.entePalette) private var palette
    let gallery: LocalGalleryModel
    let email: String
    let openAccount: () -> Void

    final class Coordinator {
        var hosts: [UIViewController] = []
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UITabBarController {
        let tabs = UITabBarController()
        let photos = UINavigationController(
            rootViewController: LibraryController(
                gallery: gallery,
                resting: clear(
                    EnteTheme(app: .photos) {
                        Wordmark(height: 28)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    }, in: context.coordinator),
                profile: profile(in: context.coordinator)))
        photos.tabBarItem = UITabBarItem(
            title: Strings.photosTab, image: UIImage(systemName: "photo.fill.on.rectangle.fill"),
            tag: 0)

        let collections = UINavigationController()
        collections.navigationBar.prefersLargeTitles = true
        collections.viewControllers = [
            UIHostingController(
                rootView: EnteTheme(app: .photos) {
                    CollectionsView(gallery: gallery, presenter: { [weak tabs] in tabs }) {
                        [weak collections, gallery] album, cover in
                        collections?.pushViewController(
                            Self.page(album, in: gallery, from: cover), animated: true)
                    }
                })
        ]
        collections.tabBarItem = UITabBarItem(
            title: Strings.collections, image: UIImage(systemName: "rectangle.stack.fill"), tag: 1)

        tabs.viewControllers = [photos, collections]
        if #available(iOS 26, *) { tabs.tabBarMinimizeBehavior = .never }
        return tabs
    }

    func updateUIViewController(_ tabs: UITabBarController, context: Context) {
        tabs.view.tintColor = UIColor(palette.primary)
    }

    static func dismantleUIViewController(_ tabs: UITabBarController, coordinator: Coordinator) {
        coordinator.hosts.removeAll()
        for controller in tabs.viewControllers ?? [] {
            if let nav = controller as? UINavigationController {
                for child in nav.viewControllers {
                    (child as? LibraryController)?.teardown()
                }
            }
        }
        if tabs.presentedViewController != nil {
            tabs.dismiss(animated: false)
        }
    }

    private static func page(_ album: Album, in gallery: LocalGalleryModel, from cover: UIView?)
        -> UIViewController
    {
        let title = UILabel()
        title.text = album.title
        title.font = .rounded(22, upTo: 28)
        title.adjustsFontForContentSizeCategory = true
        title.accessibilityTraits = .header
        let page = LibraryController(gallery: gallery, album: album, resting: title)
        page.navigationItem.largeTitleDisplayMode = .never
        if #available(iOS 18, *), let cover {
            page.preferredTransition = .zoom { [weak cover] _ in cover }
        }
        return page
    }

    private func profile(in coordinator: Coordinator) -> UIBarButtonItem {
        let button = clear(
            EnteTheme(app: .photos) {
                Button(action: openAccount) {
                    Avatar(email, size: .large)
                        .padding(6).glassCircle()
                }
                .accessibilityLabel(Strings.accounts)
                .accessibilityValue(email)
            }, in: coordinator)
        button.frame.size = CGSize(width: 44, height: 44)
        let item = UIBarButtonItem(customView: button)
        if #available(iOS 26, *) { item.hidesSharedBackground = true }
        return item
    }

    private func clear(_ content: some View, in coordinator: Coordinator) -> UIView {
        let host = UIHostingController(rootView: content.ignoresSafeArea())
        host.view.backgroundColor = .clear
        coordinator.hosts.append(host)
        return host.view
    }
}
