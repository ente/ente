import CoreMedia

struct ClipEdit: Equatable {
    static let longest = Double(SpaceModel.limits.maxVideoDurationMs) / 1000
    static let shortest = Double(SpaceModel.limits.minClipDurationMs) / 1000

    let duration: Double
    private(set) var start = 0.0
    private(set) var end: Double
    private(set) var cover = 0.0
    var isMuted = false

    private var shortest: Double { min(Self.shortest, duration) }
    var length: Double { end - start }

    init(duration: Double) {
        self.duration = duration
        end = min(duration, Self.longest)
    }

    mutating func moveStart(to time: Double) {
        start = min(max(time, end - Self.longest, 0), end - shortest)
        moveCover(to: cover)
    }

    mutating func moveEnd(to time: Double) {
        end = max(min(time, start + Self.longest, duration), start + shortest)
        moveCover(to: cover)
    }

    mutating func slide(to time: Double) {
        let length = length
        let next = min(max(time, 0), duration - length)
        let shift = next - start
        start = next
        end = next + length
        moveCover(to: cover + shift)
    }

    mutating func moveCover(to time: Double) {
        cover = max(min(time, end - 0.001), start)
    }

    func exportsTheSame(as other: ClipEdit) -> Bool {
        start == other.start && end == other.end && isMuted == other.isMuted
    }
}

enum ClipError: Error {
    case tooLarge, failed
}

enum ClipRules {
    static let mostBytes = Int(SpaceModel.limits.maxVideoBytes)
    static let mostMilliseconds = SpaceModel.limits.maxVideoDurationMs

    static func size(for source: CGSize) -> CGSize {
        let size = clipDimensions(
            width: UInt32(source.width.rounded()), height: UInt32(source.height.rounded()))
        return CGSize(width: Int(size.width), height: Int(size.height))
    }

    static func check(bytes: Int) throws {
        if bytes > mostBytes { throw ClipError.tooLarge }
    }

    static func milliseconds(_ duration: CMTime) -> UInt32? {
        let rounded = duration.convertScale(1000, method: .roundTowardPositiveInfinity)
        guard duration.isNumeric, rounded.value > 0,
            duration.seconds <= ClipEdit.longest + 0.000_001
        else { return nil }
        return min(UInt32(rounded.value), mostMilliseconds)
    }
}
