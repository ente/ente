const segmenter = new Intl.Segmenter(undefined, { granularity: "grapheme" });

export const collectionInitial = (name: string) => {
    const first = segmenter.segment(name.trim())[Symbol.iterator]().next();
    return first.done ? "?" : first.value.segment;
};
