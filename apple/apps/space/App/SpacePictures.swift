import ImageIO
import Observation
import UIKit

@MainActor
@Observable
final class SpacePictures {
    final class Decoded: Sendable {
        let image: UIImage
        let original: CGSize

        init(image: UIImage, original: CGSize) {
            self.image = image
            self.original = original
        }

        fileprivate func fills(_ pixels: CGSize) -> Bool {
            image.size.width >= original.width * original.scale(filling: pixels) * 0.98
        }
    }

    private var aspects: [String: CGFloat] = [:]
    @ObservationIgnored private var thumbHashes: [String: String] = [:]
    @ObservationIgnored private var blurs: [String: UIImage] = [:]
    @ObservationIgnored private var source: (any SpaceSource)?
    @ObservationIgnored private(set) var cache = newCache()
    // iOS can empty the cache at any time, so this also finds a picture that only a view still
    // holds.
    @ObservationIgnored private var living: [String: NSHashTable<UIImage>] = [:]
    @ObservationIgnored private var loading: [String: Task<Data, any Error>] = [:]
    @ObservationIgnored private var held: [String: Data] = [:]
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []
    private static let mostLoads = 6
    // Goes up when the server can be reached again, so that pictures that are missing try again.
    private(set) var attempt = 0
    // Pictures the server no longer has, or no longer shows this person.
    private(set) var gone: Set<String> = []

    private static func newCache() -> NSCache<NSString, Decoded> {
        let cache = NSCache<NSString, Decoded>()
        cache.totalCostLimit = 96 << 20
        return cache
    }

    func attach(_ source: (any SpaceSource)?) {
        self.source = source
        cache = Self.newCache()
        living = [:]
        thumbHashes = [:]
        blurs = [:]
        loading = [:]
        held = [:]
        gone = []
    }

    func retry() { attempt += 1 }

    func aspect(_ id: String) -> CGFloat { aspects[id] ?? 1.5 }

    func printAspect(_ id: String) -> CGFloat { min(max(aspect(id), 0.72), 1.6) }

    func note(_ aspect: CGFloat?, for id: String) {
        if let aspect, aspects[id] != aspect { aspects[id] = aspect }
    }

    func note(thumbHash: String?, for id: String) { thumbHashes[id] = thumbHash }

    func blur(_ id: String) -> UIImage? {
        if let blur = blurs[id] { return blur }
        guard let hash = thumbHashes.removeValue(forKey: id),
            let blur = placeholder(thumbHash: hash).flatMap(UIImage.init)
        else { return nil }
        blurs[id] = blur
        return blur
    }

    func hold(_ upload: SpaceUpload, as id: String) {
        held[id] = upload.jpeg
        note(CGFloat(upload.width) / CGFloat(upload.height), for: id)
    }

    func release(_ ids: some Sequence<String>) {
        for id in ids { held[id] = nil }
    }

    func decoded(_ id: String) -> UIImage? {
        living[id]?.allObjects.max { $0.size.width < $1.size.width }
    }

    func image(_ id: String, filling pixels: CGSize) async -> UIImage? {
        let cache = cache
        if let decoded = cache.object(forKey: id as NSString), decoded.fills(pixels) {
            return decoded.image
        }
        guard let data = try? await data(id), !Task.isCancelled,
            let decoded = await Self.decode(data, filling: pixels), self.cache === cache
        else { return nil }
        let size = decoded.image.size
        cache.setObject(decoded, forKey: id as NSString, cost: Int(size.width * size.height) * 4)
        let images =
            living[id] ?? NSHashTable(options: [.weakMemory, .objectPointerPersonality])
        images.add(decoded.image)
        living[id] = images
        if aspects[id] == nil { aspects[id] = size.width / size.height }
        return decoded.image
    }

    func jpeg(_ id: String, edge: CGFloat) async throws -> Data? {
        await Self.jpeg(try await data(id), edge: edge)?.jpeg
    }

    private func data(_ id: String) async throws -> Data {
        if let held = held[id] { return held }
        if let running = loading[id] { return try await running.value }
        guard let source else { throw CancellationError() }
        await waitForTurn()
        defer { endTurn() }
        try Task.checkCancellation()
        guard self.source === source else { throw CancellationError() }
        if let running = loading[id] { return try await running.value }
        let task = Task { try await source.picture(id) }
        loading[id] = task
        defer { if loading[id] == task { loading[id] = nil } }
        do { return try await task.value } catch SpaceError.NotFound {
            if self.source === source { gone.insert(id) }
            throw SpaceError.NotFound
        }
    }

    // The newest request goes first. After a fast scroll that is the one on screen, and those that
    // were scrolled past find themselves cancelled when their turn comes.
    private func waitForTurn() async {
        if loads < Self.mostLoads {
            loads += 1
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    private func endTurn() {
        if let next = waiting.popLast() { next.resume() } else { loads -= 1 }
    }

    nonisolated static func jpeg(_ data: Data, edge: CGFloat) async -> SpaceUpload? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = source.upright(edge: edge)
        else { return nil }
        return SpaceUpload(image)
    }

    nonisolated private static func decode(_ data: Data, filling pixels: CGSize) async -> Decoded? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let size = source.uprightSize,
            let image = source.upright(
                edge: max(size.width, size.height) * size.scale(filling: pixels))
        else { return nil }
        return Decoded(image: UIImage(cgImage: image), original: size)
    }
}

extension UIImage {
    fileprivate convenience init?(_ placeholder: Placeholder) {
        let width = Int(placeholder.width)
        guard let pixels = CGDataProvider(data: placeholder.rgba as CFData),
            let image = CGImage(
                width: width, height: Int(placeholder.height), bitsPerComponent: 8,
                bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: pixels, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        self.init(cgImage: image)
    }
}

extension CGSize {
    fileprivate func scale(filling size: CGSize) -> CGFloat {
        min(max(size.width / width, size.height / height), 1)
    }
}

extension CGImageSource {
    fileprivate var uprightSize: CGSize? {
        guard
            let properties = CGImageSourceCopyPropertiesAtIndex(self, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
            let height = properties[kCGImagePropertyPixelHeight] as? CGFloat
        else { return nil }
        let turned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    func upright(edge: CGFloat) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(
            self, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: edge,
            ] as [CFString: Any] as CFDictionary)
    }
}
