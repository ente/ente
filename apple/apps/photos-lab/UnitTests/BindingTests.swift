import EnteAccounts
import EnteLocalMediaUnstable
import Foundation
import XCTest

@testable import PhotosLab

final class BindingTests: XCTestCase {
    func testExternalLoginStoreAndLocalGalleryStoreRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(
                path: "photos-lab-binding-test-\(UUID().uuidString)",
                directoryHint: .isDirectory
            )
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let localDir = try LocalGalleryRoots.ensureLocalDirectory(baseURL: tempDir)
        let excluded = try localDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(excluded.isExcludedFromBackup, true)

        let localStore = try LocalGalleryRoots.openLocalGalleryStore(baseURL: tempDir)
        let identity = localStore.identity()
        XCTAssertFalse(identity.storeId.isEmpty)
        XCTAssertEqual(identity.schemaVersion, 1)

        let ticket = try localStore.beginScan(
            scopeKey: "ios:main",
            sourceKind: .photoKit,
            scanId: "scan-1",
            kind: .full,
            mediaStoreVersion: nil,
            nowUs: 1000
        )
        let assetA = makeAsset(id: "IOS-A", captureUs: 10_000)
        let assetB = makeAsset(id: "IOS-B", captureUs: 20_000)
        let batchReport = try localStore.applyAssetBatch(ticket: ticket, assets: [assetA, assetB])
        XCTAssertEqual(batchReport.upserted, 2)

        let completeReport = try localStore.completeScan(
            ticket: ticket,
            outcome: .fullCompleted(
                checkpointBlob: Data("tok-1".utf8),
                unseenPolicy: .markDeletedOrHidden,
                mediaStoreVersion: nil,
                androidAlbums: [],
                completedAtUs: 2000
            )
        )
        XCTAssertTrue(completeReport.checkpointAdvanced)

        let page = try localStore.queryVisiblePage(scopeKey: "ios:main", cursor: nil, limit: 10)
        XCTAssertEqual(page.items.count, 2)
        let itemB = try XCTUnwrap(page.items.first { $0.locator == .photoKit(localId: "IOS-B") })
        XCTAssertTrue(
            try localStore.checkAssetVisible(
                sourceId: itemB.sourceId,
                expectedVisibilityEpoch: itemB.visibilityEpoch
            )
        )

        let beforeNarrow = try localStore.changesSince(
            expectedStoreId: identity.storeId, afterChangeSeq: 0, limit: 10
        ).maxChangeSeq
        let newEpoch = try localStore.notifyPermissionNarrowed(
            scopeKey: "ios:main", sourceKind: .photoKit, nowUs: 3000)
        XCTAssertEqual(newEpoch, itemB.visibilityEpoch + 1)
        let quarantined = try localStore.queryVisiblePage(
            scopeKey: "ios:main", cursor: nil, limit: 10
        )
        XCTAssertTrue(quarantined.items.isEmpty)
        XCTAssertFalse(
            try localStore.checkAssetVisible(
                sourceId: itemB.sourceId,
                expectedVisibilityEpoch: itemB.visibilityEpoch
            )
        )
        let delta = try localStore.changesSince(
            expectedStoreId: identity.storeId, afterChangeSeq: beforeNarrow, limit: 10
        )
        XCTAssertEqual(delta.scopes.count, 1)
        XCTAssertEqual(delta.scopes[0].scopeKey, "ios:main")
        XCTAssertEqual(delta.scopes[0].visibilityEpoch, newEpoch)
        XCTAssertFalse(delta.scopes[0].isVisible)

        let rustStore = RustLoginStore(
            package: "io.ente.photos",
            version: "0.1.0",
            passkeyRedirect: "ente-cli://passkey",
            storage: EmptyAccountStorage()
        )
        let selected = try selectedLoginId(store: rustStore)
        XCTAssertNil(selected)
    }

    private final class EmptyAccountStorage: AccountStorage {
        func readVault() throws -> Data? { nil }
        func readKey() throws -> Data? { nil }
        func writeVault(bytes: Data) throws { XCTFail("Unexpected vault write") }
        func writeKey(bytes: Data) throws { XCTFail("Unexpected key write") }
    }

    private func makeAsset(id: String, captureUs: Int64) -> ScannedAsset {
        ScannedAsset(
            locator: .photoKit(localId: id),
            mediaType: .image,
            subtypesMask: 0,
            playbackStyle: .image,
            sourceType: 1,
            isIcloudShared: false,
            isHidden: false,
            isFavorite: false,
            isDrm: false,
            captureTimeUs: captureUs,
            modifiedAtUs: captureUs,
            addedAtUs: nil,
            pixelW: 4032,
            pixelH: 3024,
            orientation: nil,
            durationMs: nil,
            captureFpsMilli: nil,
            relativePath: nil,
            mimeType: nil,
            documentId: nil,
            originalDocumentId: nil,
            instanceId: nil,
            revisionStamp: "r1",
            generationModified: nil,
            burstId: nil,
            representsBurst: false,
            hasAdjustments: false,
            displayName: nil,
            sizeBytes: nil,
            cloudId: nil,
            availability: .available
        )
    }
}
