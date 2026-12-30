import Foundation

extension Person: Identifiable {}
extension Post: Identifiable {}
extension Comment: Identifiable {}
extension CommentReaction: Identifiable {
    public var id: String { actor.id }
}
extension Message: Identifiable {}
extension FriendRequest: Identifiable {}
extension Friend: Identifiable {
    public var id: String { person.id }
}

extension Person {
    var displayName: String { name ?? "@\(username)" }
    var isStranger: Bool { name == nil }
    var avatar: String { picture ?? "" }
    var initial: String { (name ?? username).prefix(1).uppercased() }
}

extension Photo {
    var aspect: CGFloat? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return CGFloat(width) / CGFloat(height)
    }
}

extension Post {
    var createdAt: Date { Date(timeIntervalSince1970: Double(createdAtMs) / 1000) }
    var age: String { createdAt.postAge() }
    var spokenAge: String { createdAt.spokenPostAge() }
    var isShowable: Bool { readable && !photos.isEmpty }
    var isVideo: Bool { photos.contains(where: \.video) }

    func photo(at page: Int) -> Photo {
        photos[min(max(page, 0), photos.count - 1)]
    }

    mutating func setLiked(_ liked: Bool) {
        guard liked != self.liked else { return }
        self.liked = liked
        likes += liked ? 1 : -1
    }
}

extension [Post] {
    var newestFirst: Self { sorted { $0.createdAtMs > $1.createdAtMs } }
}

extension SpaceModel {
    nonisolated static let limits = spaceLimits()
}
