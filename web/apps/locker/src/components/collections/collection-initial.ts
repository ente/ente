const segmenter =
    typeof Intl !== "undefined" && "Segmenter" in Intl
        ? new Intl.Segmenter(undefined, { granularity: "grapheme" })
        : undefined;

export const collectionInitial = (name: string) => {
    const trimmed = name.trim();
    const first = segmenter
        ? segmenter.segment(trimmed)[Symbol.iterator]().next().value?.segment
        : Array.from(trimmed)[0];
    return first ?? "?";
};
