import Foundation

public struct WidgetSnapshots<Content: Codable & Sendable>: Sendable {
    public struct Snapshot: Sendable {
        public let content: Content
        public let files: [String: Data]
        public let expires: Date
    }

    public enum Reading: Sendable {
        case nothing, expired
        case current(Snapshot)
    }

    private struct Manifest: Codable {
        static var name: String { "manifest.json" }

        let content: Content
        let files: [String: String]
        let expires: Date
    }

    private struct Page: Codable {
        static var name: String { "page.json" }

        let id: UUID
        let number: Int
    }

    private let folder: URL

    private var manifest: URL { folder.appending(path: Manifest.name) }

    public init(group: String, name: String) {
        guard
            let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group)
        else { preconditionFailure("Missing App Group \(group)") }
        self.init(folder: container.appending(path: "WidgetSnapshots/\(name)"))
    }

    public init(folder: URL) { self.folder = folder }

    public func publish(_ content: Content, files: [String: Data], expires: Date) throws {
        let id = UUID().uuidString
        let fresh = folder.appending(path: id)
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        try excludeFromBackup()
        for (name, data) in files { try write(data, to: fresh.appending(path: name)) }

        let paths = Dictionary(uniqueKeysWithValues: files.keys.map { ($0, "\(id)/\($0)") })
        let next = Manifest(content: content, files: paths, expires: expires)
        let data = try JSONEncoder().encode(next)
        if Task.isCancelled {
            try? remove(fresh)
            throw CancellationError()
        }
        try write(data, to: manifest)

        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path)
        where name != id && UUID(uuidString: name) != nil {
            try remove(folder.appending(path: name))
        }
    }

    public var isPublished: Bool { FileManager.default.fileExists(atPath: manifest.path) }

    public func revoke() throws {
        try remove(manifest)
        try remove(folder)
    }

    private func readManifest() -> Manifest? {
        guard let data = try? Data(contentsOf: manifest) else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: data)
    }

    public func contains(_ content: Content, expires: Date) -> Bool where Content: Equatable {
        guard let saved = readManifest(), saved.expires == expires, saved.content == content else {
            return false
        }
        return saved.files.values.allSatisfy {
            FileManager.default.isReadableFile(atPath: folder.appending(path: $0).path)
        }
    }

    public func read(at date: Date) -> Reading {
        guard let saved = readManifest() else { return .nothing }
        guard date < saved.expires else { return .expired }
        guard
            let files = try? saved.files.mapValues({
                try Data(contentsOf: folder.appending(path: $0))
            })
        else { return .nothing }
        return .current(Snapshot(content: saved.content, files: files, expires: saved.expires))
    }

    public func page(of id: UUID) -> Int {
        guard let data = try? Data(contentsOf: folder.appending(path: Page.name)),
            let page = try? JSONDecoder().decode(Page.self, from: data), page.id == id
        else { return 0 }
        return page.number
    }

    public func turn(to number: Int, of id: UUID) throws {
        let page = Page(id: id, number: number)
        try write(JSONEncoder().encode(page), to: folder.appending(path: Page.name))
    }

    private func write(_ data: Data, to file: URL) throws {
        try data.write(
            to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func remove(_ file: URL) throws {
        do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {}
    }

    private func excludeFromBackup() throws {
        var folder = folder
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try folder.setResourceValues(attributes)
    }
}
