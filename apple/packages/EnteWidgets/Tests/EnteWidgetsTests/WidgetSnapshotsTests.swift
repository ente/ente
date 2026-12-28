import EnteWidgets
import Foundation
import Testing

struct WidgetSnapshotsTests {
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let tomorrow = Date(timeIntervalSince1970: 1_800_086_400)
    private let photo = Data("photo".utf8)

    private var snapshots: WidgetSnapshots<String> { WidgetSnapshots(folder: folder) }

    private func current(at date: Date) throws -> WidgetSnapshots<String>.Snapshot {
        guard case .current(let snapshot) = snapshots.read(at: date) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return snapshot
    }

    private func directories() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey]
        )
        .filter { try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true }
    }

    private func isNothing(at date: Date) -> Bool {
        if case .nothing = snapshots.read(at: date) { true } else { false }
    }

    @Test func aPublishedSnapshotIsRead() throws {
        #expect(isNothing(at: now))
        try snapshots.publish("one", files: ["photo": photo], expires: tomorrow)
        let snapshot = try current(at: now)
        #expect(snapshot.content == "one" && snapshot.expires == tomorrow)
        #expect(snapshot.files == ["photo": photo])
        #expect(
            try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
                == true)
    }

    @Test func theNextSnapshotReplacesTheLast() throws {
        try snapshots.publish("one", files: ["photo": photo], expires: tomorrow)
        let first = try directories()
        try snapshots.publish("two", files: ["face": Data()], expires: tomorrow)
        let snapshot = try current(at: now)
        #expect(snapshot.content == "two" && snapshot.files == ["face": Data()])
        let second = try directories()
        #expect(first.count == 1 && second.count == 1 && first != second)
    }

    @Test func aSnapshotExpires() throws {
        try snapshots.publish("one", files: ["photo": photo], expires: tomorrow)
        #expect(try current(at: tomorrow - 1).content == "one")
        guard case .expired = snapshots.read(at: tomorrow) else {
            Issue.record("Still readable once expired")
            return
        }
    }

    @Test func revokingLeavesNothingBehind() throws {
        try snapshots.publish("one", files: ["photo": photo], expires: tomorrow)
        try snapshots.revoke()
        #expect(isNothing(at: now) && !FileManager.default.fileExists(atPath: folder.path))
        try snapshots.revoke()
        try snapshots.publish("two", files: [:], expires: tomorrow)
        #expect(try current(at: now).content == "two")
    }

    @Test func thePageLastsAsLongAsWhatItBelongsTo() throws {
        let album = UUID()
        try snapshots.publish("one", files: ["photo": photo], expires: tomorrow)
        #expect(snapshots.page(of: album) == 0)
        try snapshots.turn(to: 2, of: album)
        #expect(snapshots.page(of: album) == 2 && snapshots.page(of: UUID()) == 0)
        try snapshots.publish("one", files: ["photo": photo], expires: tomorrow + 1)
        #expect(snapshots.page(of: album) == 2)
        #expect(try current(at: now).files == ["photo": photo])
        try snapshots.revoke()
        #expect(snapshots.page(of: album) == 0)
        #expect(throws: (any Error).self) { try snapshots.turn(to: 1, of: album) }
    }

    @Test func aMissingFileReadsAsNothing() throws {
        try snapshots.publish("one", files: ["photo": photo], expires: tomorrow)
        let directory = try #require(try directories().first)
        try FileManager.default.removeItem(at: directory.appending(path: "photo"))
        #expect(isNothing(at: now))
    }

    @Test func publishingLeavesNonSnapshotFilesAlone() throws {
        #expect(!snapshots.isPublished)
        try snapshots.publish("one", files: ["photo": photo], expires: tomorrow)
        #expect(snapshots.isPublished)
        let temp = folder.appending(path: ".dat.nosync1234")
        try Data("page".utf8).write(to: temp)
        try snapshots.publish("two", files: ["photo": photo], expires: tomorrow)
        #expect(try current(at: now).content == "two")
        #expect(try directories().count == 1)
        #expect(FileManager.default.fileExists(atPath: temp.path))
        try snapshots.revoke()
        #expect(!snapshots.isPublished)
    }
}
