extension Array where Element == Comment {
    mutating func update(_ person: Person) {
        for index in indices {
            if self[index].author.id == person.id { self[index].author = person }
            for i in self[index].reactions.indices
            where self[index].reactions[i].actor.id == person.id {
                self[index].reactions[i].actor = person
            }
        }
    }

    mutating func removeReaction(by actorID: String, from commentID: String) -> (
        CommentReaction, Int
    )? {
        guard let index = firstIndex(where: { $0.id == commentID }),
            let i = self[index].reactions.firstIndex(where: { $0.actor.id == actorID })
        else { return nil }
        return (self[index].reactions.remove(at: i), i)
    }

    mutating func restore(_ reaction: CommentReaction, at position: Int, on commentID: String) {
        guard let index = firstIndex(where: { $0.id == commentID }),
            !self[index].reactions.contains(where: { $0.actor.id == reaction.actor.id })
        else { return }
        let i = Swift.min(position, self[index].reactions.count)
        self[index].reactions.insert(reaction, at: i)
    }
}
