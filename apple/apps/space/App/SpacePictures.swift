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

    private struct Request: Hashable {
        let id: String
        let pixels: CGSize
    }

    @ObservationIgnored private var decodes: [Request: Task<Decoded?, Never>] = [:]
    private var aspects: [String: CGFloat] = [:]
    @ObservationIgnored private var thumbHashes: [String: String] = [:]
    @ObservationIgnored private var blurs: [String: UIImage] = [:]
    @ObservationIgnored private var fetcher: ((String) async throws -> Data)?
    @ObservationIgnored private var token = UUID()
    @ObservationIgnored private(set) var cache = newCache()
    @ObservationIgnored private var living: [String: NSHashTable<UIImage>] = [:]
    @ObservationIgnored private var loading: [String: Task<Data, any Error>] = [:]
    @ObservationIgnored private var held: [String: Data] = [:]
    private let reads = Slots(6)
    private let rendering = Slots(4)
    private(set) var attempt = 0
    private(set) var gone: Set<String> = []

    private static func newCache() -> NSCache<NSString, Decoded> {
        let cache = NSCache<NSString, Decoded>()
        cache.totalCostLimit = 96 << 20
        return cache
    }

    func attach(_ fetcher: ((String) async throws -> Data)?) {
        self.fetcher = fetcher
        evictDecoded()
        thumbHashes = [:]
        held = [:]
        gone = []
    }

    func evictDecoded() {
        token = UUID()
        decodes.values.forEach { $0.cancel() }
        decodes = [:]
        cache = Self.newCache()
        living = [:]
        blurs = [:]
        loading.values.forEach { $0.cancel() }
        loading = [:]
        retry()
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

    func hold(_ upload: NewPhoto, as id: String) {
        held[id] = upload.bytes
        note(CGFloat(upload.width) / CGFloat(upload.height), for: id)
    }

    func release(_ ids: some Sequence<String>) {
        for id in ids { held[id] = nil }
    }

    func decoded(_ id: String) -> UIImage? {
        living[id]?.allObjects.max { $0.size.width < $1.size.width }
    }

    func image(_ id: String, filling pixels: CGSize) async -> UIImage? {
        if let cached = cache.object(forKey: id as NSString), cached.fills(pixels) {
            return cached.image
        }
        let current = token
        let request = Request(id: id, pixels: pixels)
        let result: Decoded?
        if let running = decodes[request] {
            result = await running.value
        } else {
            guard let bytes = try? await data(id), token == current, !Task.isCancelled else {
                return nil
            }
            await rendering.acquire()
            defer { rendering.release() }
            guard token == current, !Task.isCancelled else { return nil }
            if let cached = cache.object(forKey: id as NSString), cached.fills(pixels) {
                return cached.image
            }
            let task = decodes[request] ?? Task { await Self.decode(bytes, filling: pixels) }
            decodes[request] = task
            result = await task.value
            if decodes[request] == task { decodes[request] = nil }
        }
        guard let decoded = result, token == current, !Task.isCancelled else { return nil }
        let size = decoded.image.size
        if let cached = cache.object(forKey: id as NSString), cached.image.size.width >= size.width
        {
            return cached.image
        }
        cache.setObject(decoded, forKey: id as NSString, cost: Int(size.width * size.height) * 4)
        let images = living[id] ?? NSHashTable(options: [.weakMemory, .objectPointerPersonality])
        images.add(decoded.image)
        living[id] = images
        if aspects[id] == nil { aspects[id] = size.width / size.height }
        return decoded.image
    }

    func jpeg(_ id: String, edge: CGFloat) async throws -> Data? {
        let current = token
        let bytes = try await data(id)
        await rendering.acquire()
        defer { rendering.release() }
        try Task.checkCancellation()
        guard current == token else { throw CancellationError() }
        return await Self.jpeg(bytes, edge: edge)?.bytes
    }

    private func data(_ id: String) async throws -> Data {
        if let held = held[id] { return held }
        if let running = loading[id] { return try await running.value }
        guard let fetcher else { throw CancellationError() }
        let current = token
        await reads.acquire()
        defer { reads.release() }
        try Task.checkCancellation()
        guard token == current else { throw CancellationError() }
        if let running = loading[id] { return try await running.value }
        let task = Task { try await fetcher(id) }
        loading[id] = task
        defer { if loading[id] == task { loading[id] = nil } }
        do { return try await task.value } catch SpaceError.NotFound {
            if token == current { gone.insert(id) }
            throw SpaceError.NotFound
        }
    }

    @MainActor
    private final class Slots {
        private var available: Int
        private var waiting: [CheckedContinuation<Void, Never>] = []

        init(_ available: Int) { self.available = available }

        func acquire() async {
            if available > 0 {
                available -= 1
            } else {
                await withCheckedContinuation { waiting.append($0) }
            }
        }

        func release() {
            if let next = waiting.popLast() { next.resume() } else { available += 1 }
        }
    }

    nonisolated static func jpeg(_ data: Data, edge: CGFloat) async -> NewPhoto? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = source.upright(edge: edge)
        else { return nil }
        return NewPhoto(image)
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
