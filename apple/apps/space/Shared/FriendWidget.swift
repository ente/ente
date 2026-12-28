import EnteWidgets
import Foundation

enum FriendWidget {
    static let kind = "SpaceFriends"
    static let settingsLink = URL(string: "entespacedemo://widget/settings")

    static var snapshots: WidgetSnapshots<WidgetContent> {
        WidgetSnapshots(group: "group.io.ente.space.demo.widgets", name: "friends")
    }

}

struct WidgetContent: Codable, Equatable {
    var post: WidgetPost?
}

struct WidgetPost: Codable, Equatable {
    static let limit = 5
    static let face = "face"

    static func photo(_ page: Int) -> String { "photo-\(page)" }

    let tap: UUID
    let name: String
    let username: String
    let initial: String
    let isNamesake: Bool
    let createdAt: Date
    // One for each picture the snapshot carries, in the post's order.
    var videos: [Bool]

    func link(to page: Int) -> URL? {
        URL(string: "entespacedemo://widget/post/\(tap)/\(page)")
    }
}
