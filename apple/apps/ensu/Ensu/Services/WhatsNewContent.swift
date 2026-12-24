import Foundation

struct WhatsNewEntry: Equatable {
    let title: String
    let description: String
}

enum WhatsNewContent {
    static let version = 4
    static let entries: [WhatsNewEntry] = [
        WhatsNewEntry(
            title: "Your To Do list",
            description:
                "Add tasks with due dates, review your list, and mark tasks done in chat."
        ),
        WhatsNewEntry(
            title: "Background replies",
            description:
                "Ask a question, switch apps, and read the answer right from your notification."
        ),
        WhatsNewEntry(
            title: "Live dictation",
            description:
                "Speak, watch your words appear, then edit before sending. Requires over 4 GB of RAM."
        ),
    ]
}
