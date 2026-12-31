struct Conversation {
    var messages: [Message] = []
    private(set) var earlier: String?
    private var paged = false

    mutating func show(_ incoming: [Message], before: String?) {
        if paged, let first = incoming.first,
            let start = messages.firstIndex(where: { $0.id == first.id })
        {
            messages = messages[..<start] + incoming
        } else {
            messages = incoming
            earlier = before
            paged = false
        }
    }

    mutating func prepend(_ page: Messages) {
        messages = page.messages + messages
        earlier = page.earlier
        paged = true
    }
}
