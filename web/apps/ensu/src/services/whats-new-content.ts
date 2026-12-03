export interface WhatsNewEntry {
    readonly title: string;
    readonly description: string;
}

export const whatsNewVersion = 4;

export const whatsNewEntries: readonly WhatsNewEntry[] = [
    {
        title: "Your To Do list",
        description:
            "Add tasks with due dates, review your list, and mark tasks done in chat.",
    },
    {
        title: "Live dictation",
        description:
            "Speak, watch your words appear, then edit before sending.",
    },
];
