import EnteDeviceMedia
import UIKit

extension UIViewController {
    func share(
        _ photos: [Photo], from gallery: LocalGalleryModel, shared: @escaping () -> Void = {}
    ) async {
        let expectedEpoch = gallery.currentEpoch
        guard let leases = try? await gallery.export(photos) else {
            if gallery.isActive, gallery.currentEpoch == expectedEpoch {
                explain(Strings.couldNotShare)
            }
            return
        }
        guard gallery.isActive, gallery.currentEpoch == expectedEpoch,
            viewIfLoaded?.window != nil, presentedViewController == nil
        else {
            leases.forEach { $0.release() }
            return
        }
        let sheet = ShareSheet(
            activityItems: leases.flatMap(\.namedFiles), applicationActivities: nil)
        sheet.leases = leases
        sheet.completionWithItemsHandler = { _, completed, _, _ in if completed { shared() } }
        present(sheet, animated: true)
    }

    @discardableResult
    func setFavorite(_ favorite: Bool, _ photos: [Photo], in gallery: LocalGalleryModel) async
        -> Bool
    {
        let expectedEpoch = gallery.currentEpoch
        let done = await gallery.setFavorite(favorite, photos)
        if !done, gallery.isActive, gallery.currentEpoch == expectedEpoch {
            explain(Strings.couldNotChange)
        }
        return done
    }

    @discardableResult
    func delete(_ photos: [Photo], from gallery: LocalGalleryModel) async -> Bool {
        let expectedEpoch = gallery.currentEpoch
        let outcome = await gallery.delete(photos)
        if outcome?.wasCancelled == true { return false }
        let done =
            outcome.map {
                $0.failedBatchError == nil && $0.skippedNotDeletableIdentifiers.isEmpty
            } ?? false
        if !done, gallery.isActive, gallery.currentEpoch == expectedEpoch {
            explain(Strings.couldNotDelete)
        }
        return done
    }

    private func explain(_ message: String) {
        guard viewIfLoaded?.window != nil, presentedViewController == nil else { return }
        let alert = UIAlertController(title: message, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.ok, style: .cancel))
        present(alert, animated: true)
    }
}

private final class ShareSheet: UIActivityViewController {
    var leases: [AssetLease] = []
}

extension AssetLease {
    fileprivate var namedFiles: [URL] {
        files.map { file in
            guard let name = assetOriginalFilename else { return file.fileURL }
            let named = directoryURL.appendingPathComponent(
                URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
            ).appendingPathExtension(file.fileURL.pathExtension)
            try? FileManager.default.linkItem(at: file.fileURL, to: named)
            return FileManager.default.fileExists(atPath: named.path) ? named : file.fileURL
        }
    }
}
