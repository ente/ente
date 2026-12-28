import EnteWidgets
import Foundation

struct WidgetSettings: Codable, Equatable {
    struct Published: Codable, Equatable {
        let postID: String?
        let authorID: String?
        let avatar: String?
        var content: WidgetContent
    }

    struct Record: Codable, Equatable {
        var published: Published
        let at: Date
    }

    var ids: Set<String>
    var record: Record?

    func post(in posts: [SpacePost], friends: [SpacePerson]) -> SpacePost? {
        let selected = ids.intersection(friends.map(\.id))
        return posts.first {
            selected.contains($0.author.id) && !$0.unavailable && !$0.images.isEmpty
        }
    }
}

extension WidgetSettings {
    // An update can change the shape of `record`. The chosen friends have to survive that.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        ids = try values.decode(Set<String>.self, forKey: .ids)
        record = try? values.decode(Record.self, forKey: .record)
    }
}

struct WidgetStore {
    let settings: URL
    let snapshots: WidgetSnapshots<WidgetContent>

    static var shared: Self { named("friends", FriendWidget.snapshots) }

    private static func named(
        _ name: String, _ snapshots: WidgetSnapshots<WidgetContent>
    ) -> Self {
        guard
            let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: "group.io.ente.space.demo")
        else { preconditionFailure("Missing the Space App Group") }
        return Self(settings: container.appending(path: "\(name).json"), snapshots: snapshots)
    }

    func read() -> WidgetSettings? {
        guard let data = try? Data(contentsOf: settings) else { return nil }
        return try? JSONDecoder().decode(WidgetSettings.self, from: data)
    }

    func save(_ widget: WidgetSettings) {
        do {
            try JSONEncoder().encode(widget).write(to: settings, options: .atomic)
        } catch {
            assertionFailure("Could not save the Space widget settings: \(error)")
        }
    }
}
