import SwiftUI

struct SpacePerson: Identifiable, Hashable {
    let id: String
    var name: String
    var username: String
    var avatar: String
}

struct SpacePost: Identifiable, Hashable {
    let id: String
    var author: SpacePerson
    let images: [String]
    var aspects: [CGFloat?] = []
    var thumbHashes: [String?] = []
    let caption: String
    let createdAt: Date
    var liked: Bool
    var likes: Int
    let comments: Int
    let isNew: Bool
    var videos: Set<String> = []
    let unavailable: Bool

    var isVideo: Bool { !videos.isEmpty }

    func picture(on page: Int) -> String { images[min(max(page, 0), images.count - 1)] }

    mutating func setLiked(_ liked: Bool) {
        guard liked != self.liked else { return }
        self.liked = liked
        likes += liked ? 1 : -1
    }

    var age: String { createdAt.postAge() }
    var spokenAge: String { createdAt.spokenPostAge() }
}

struct SpaceQuote: Hashable {
    let postID: String
    let index: Int
    var picture: String?
}

struct SpaceComment: Identifiable, Hashable {
    let id: String
    var author: SpacePerson
    let text: String
    var isSending = false
    var canDelete = false
}

struct SpaceMessage: Identifiable, Hashable {
    let id: String
    let mine: Bool
    let text: String
    var quote: SpaceQuote?
    var loved = false
}

struct SpaceLast: Hashable {
    let text: String
    let mine: Bool
    var isHeart = false
}

struct SpaceRequest: Identifiable, Hashable {
    let id: String
    let person: SpacePerson
}
