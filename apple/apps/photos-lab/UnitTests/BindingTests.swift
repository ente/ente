import EnteAccounts
import EnteLocalMediaUnstable
import Foundation
import XCTest

@testable import PhotosLab

final class BindingTests: XCTestCase {
    func testAccountAndLocalGalleryBindings() throws {
        XCTAssertFalse(defaultApiOrigin().isEmpty)

        let tempDir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try LocalGalleryRoots.openLocalGalleryStore(baseURL: tempDir)
        XCTAssertFalse(store.identity().storeId.isEmpty)

        let localDir = tempDir.appending(path: "local")
        let values = try localDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }
}
