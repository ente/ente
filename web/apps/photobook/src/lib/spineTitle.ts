export const SPINE_TITLE_ENABLED =
    process.env.NEXT_PUBLIC_PHOTOBOOK_SPINE_TITLE_ENABLED === "true";
export const MAX_SPINE_TITLE_LENGTH = 150;

export function getSpineTitle(title?: string) {
    if (!SPINE_TITLE_ENABLED) return "";
    const text = title?.trim() ?? "";
    return text === "Untitled photobook (for spine)" ? "" : text;
}

export function getSpineTitleError(title: string) {
    return /[0-9#*]\uFE0F?\u20E3|(?![0-9#*])\p{Emoji}/u.test(title)
        ? "Emojis are not supported"
        : undefined;
}
