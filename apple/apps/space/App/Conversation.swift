struct Conversation {
    var messages: [Message] = []
    private(set) var earlier: String?
    private var paged = false
    private(set) var pageVersion = 0
    private(set) var hasQuotes = false

    func needsReload(_ summary: ChatSummary?) -> Bool {
        let target = summary?.messageId.flatMap { id in messages.last { $0.id == id } }
        return chatNeedsReload(
            summary: summary, latestId: messages.last?.id, reaction: target?.reaction,
            targetOutsidePage: target == nil && earlier != nil)
    }

    mutating func show(_ incoming: [Message], before: String?) {
        pageVersion += 1
        hasQuotes = incoming.contains { $0.quote != nil }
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
