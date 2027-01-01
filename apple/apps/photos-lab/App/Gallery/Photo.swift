import CoreGraphics
import EnteDeviceMedia
import EnteLocalMediaUnstable
import Foundation

struct Photo: Identifiable, Hashable, Sendable {
    enum Mark: Hashable, Sendable { case video, slowMotion, timeLapse, burst, panorama, animated }

    let id: String
    let sourceID: Int64?
    private(set) var epoch: UInt64
    let revision: String
    let date: Date
    let size: CGSize
    let media: MediaType
    let duration: Duration?
    let subtypes: DeviceMediaSubtypes
    let mark: Mark?
    let isFavorite: Bool

    var ratio: CGFloat { size.height > 0 ? max(0.01, size.width / size.height) : 1 }

    private var structuralRevision: Substring {
        guard let split = revision.firstIndex(of: ":") else { return revision[...] }
        return revision[revision.index(after: split)...]
    }

    func isContentEquivalent(to other: Photo) -> Bool {
        guard id == other.id, epoch == other.epoch, media == other.media, mark == other.mark
        else { return false }
        if revision == other.revision { return true }
        return isFavorite != other.isFavorite && structuralRevision == other.structuralRevision
    }

    init(_ asset: DeviceAsset, epoch: UInt64) {
        id = asset.localIdentifier
        sourceID = nil
        self.epoch = epoch
        revision = asset.revisionStamp
        date =
            asset.creationDate ?? asset.modificationDate ?? asset.addedDate
            ?? Date(timeIntervalSince1970: 0)
        size = CGSize(width: max(1, asset.pixelWidth), height: max(1, asset.pixelHeight))
        media = asset.mediaType.localMediaType
        duration =
            asset.mediaType == .video && asset.durationSeconds > 0
            ? .seconds(asset.durationSeconds) : nil
        subtypes = asset.subtypes
        isFavorite = asset.isFavorite
        mark = Self.makeMark(
            media: media, subtypes: subtypes, representsBurst: asset.representsBurst,
            isAnimated: asset.playbackStyle == .imageAnimated)
    }

    init?(_ asset: VisibleAsset) {
        guard case .photoKit(let localID) = asset.locator, let stamp = asset.revisionStamp
        else { return nil }
        id = localID
        sourceID = asset.sourceId
        epoch = 0
        revision = stamp
        date = Date(timeIntervalSince1970: Double(asset.displayTimeUs) / 1_000_000.0)
        size = CGSize(
            width: max(1, Int(asset.pixelW ?? 1)), height: max(1, Int(asset.pixelH ?? 1)))
        media = asset.mediaType
        duration = asset.mediaType == .video ? asset.durationMs.map(Duration.milliseconds) : nil
        subtypes = DeviceMediaSubtypes(rawValue: UInt(max(0, asset.subtypesMask)))
        isFavorite = asset.isFavorite
        mark = Self.makeMark(
            media: media, subtypes: subtypes, representsBurst: asset.representsBurst,
            isAnimated: asset.playbackStyle == .imageAnimated)
    }

    func withEpoch(_ epoch: UInt64) -> Photo {
        var photo = self
        photo.epoch = epoch
        return photo
    }

    private static func makeMark(
        media: MediaType, subtypes: DeviceMediaSubtypes, representsBurst: Bool, isAnimated: Bool
    ) -> Mark? {
        if subtypes.contains(.videoHighFrameRate) { return .slowMotion }
        if subtypes.contains(.videoTimelapse) { return .timeLapse }
        if media == .video { return .video }
        if representsBurst { return .burst }
        if subtypes.contains(.panorama) { return .panorama }
        if isAnimated { return .animated }
        return nil
    }
}

struct Month: Identifiable, Hashable, Sendable {
    let id: Date
    var photos: [Photo]

    var title: String {
        let thisYear = Calendar.current.isDate(id, equalTo: Date(), toGranularity: .year)
        return thisYear
            ? id.formatted(.dateTime.month(.wide)) : id.formatted(.dateTime.month(.wide).year())
    }

    static func group(_ photos: [Photo]) -> [Month] {
        var months: [Month] = []
        var byMonth: [Date: Int] = [:]
        var seen: Set<Photo.ID> = []
        var span: DateInterval?
        var currentIndex: Int?
        for photo in photos {
            guard seen.insert(photo.id).inserted else { continue }
            if let span, let currentIndex, span.start <= photo.date, photo.date < span.end {
                months[currentIndex].photos.append(photo)
            } else if let month = Calendar.current.dateInterval(of: .month, for: photo.date) {
                span = month
                if let existing = byMonth[month.start] {
                    currentIndex = existing
                    months[existing].photos.append(photo)
                } else {
                    let next = months.count
                    byMonth[month.start] = next
                    currentIndex = next
                    months.append(Month(id: month.start, photos: [photo]))
                }
            }
        }
        return months
    }
}

extension [Month] {
    var photoCount: Int { lazy.map(\.photos.count).reduce(0, +) }
}

enum MediaKind: CaseIterable, Hashable, Sendable {
    case favorite
    case video
    case livePhoto
    case portrait
    case panorama
    case slowMotion
    case timeLapse
    case cinematic
    case burst
    case screenshot
    case screenRecording
    case animated

    func matches(_ photo: Photo) -> Bool {
        switch self {
        case .favorite: photo.isFavorite
        case .video: photo.media == .video
        case .livePhoto: photo.media == .livePhoto
        case .portrait: photo.subtypes.contains(.depthEffect)
        case .panorama: photo.subtypes.contains(.panorama)
        case .slowMotion: photo.subtypes.contains(.videoHighFrameRate)
        case .timeLapse: photo.subtypes.contains(.videoTimelapse)
        case .cinematic: photo.subtypes.contains(.videoCinematic)
        case .burst: photo.mark == .burst
        case .screenshot: photo.subtypes.contains(.screenshot)
        case .screenRecording: photo.subtypes.contains(.videoScreenRecording)
        case .animated: photo.mark == .animated
        }
    }
}

enum CollectionFilter: Hashable, Sendable {
    case album(String)
    case kind(MediaKind)
}

struct Album: Identifiable, Hashable, Sendable {
    let filter: CollectionFilter
    let title: String
    let count: Int
    let cover: Photo?
    var id: CollectionFilter { filter }
}

extension PhotoSize {
    static func opened(_ photo: Photo) -> Int {
        max(1, min(full, Int((4_000_000 / max(photo.ratio, 1 / photo.ratio)).squareRoot())))
    }

    static func sharpest(_ photo: Photo) -> Int {
        let short = min(photo.size.width, photo.size.height)
        let cap = Int((16_000_000 / max(photo.ratio, 1 / photo.ratio)).squareRoot())
        return max(1, min(zoomed, short > 1 ? Int(short) : zoomed, cap))
    }
}
