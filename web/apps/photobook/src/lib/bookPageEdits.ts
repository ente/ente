import {
    isBlankPage,
    isRequiredBlankPage,
    makeBlankPage,
    normalizeBookPages,
} from "./bookPages";
import {
    alignFullSpreads,
    fullSpreadRange,
    needsSpreadBlank,
} from "./fullSpread";
import { canDeletePage, canInsertPage, MAX_PRINT_PAGES } from "./printProducts";
import type { BookPage } from "./types";

export interface BookPageEdit {
    pages: BookPage[];
    spreadPaddingCount: number;
}

export function removePhotosFromPages(
    pages: BookPage[],
    photoIds: ReadonlySet<string>,
): BookPage[] {
    return pages.map((page) => {
        const slots = page.slots.filter(
            (slot) => !slot.photoId || !photoIds.has(slot.photoId),
        );
        return slots.length === page.slots.length
            ? page
            : { ...page, slots, layoutVariant: undefined };
    });
}

export function insertBookPages(
    pages: BookPage[],
    newPage: BookPage,
    afterIndex?: number,
    count = 1,
): BookPageEdit {
    const unchanged = { pages, spreadPaddingCount: 0 };
    if (!canInsertPage(pages.length, count)) return unchanged;
    const lastIndex = pages.length - 1;
    const requestedIndex =
        afterIndex !== undefined ? afterIndex + 1 : lastIndex;
    let index = Math.max(1, Math.min(requestedIndex, lastIndex));
    if (pages[index]?.slots[0]?.spread?.side === "right") index++;
    const spreadPaddingCount = Number(needsSpreadBlank(pages, index, count));
    const insertCount = count + spreadPaddingCount;
    if (!canInsertPage(pages.length, insertCount)) return unchanged;
    const updated = [...pages];
    updated.splice(
        index,
        0,
        newPage,
        ...Array.from({ length: insertCount - 1 }, makeBlankPage),
    );
    return { pages: normalizeBookPages(updated), spreadPaddingCount };
}

export function deleteBookPage(
    pages: BookPage[],
    pageId: string,
): BookPageEdit {
    const unchanged = { pages, spreadPaddingCount: 0 };
    const index = pages.findIndex((page) => page.id === pageId);
    if (
        !canDeletePage(pages.length) ||
        index <= 0 ||
        index === pages.length - 1 ||
        isRequiredBlankPage(pages, pageId)
    )
        return unchanged;
    const { start, end } = fullSpreadRange(pages, index);
    const filtered = pages.filter((_, i) => i < start || i > end);
    const aligned = alignFullSpreads(filtered);
    const spreadPaddingCount = aligned.length - filtered.length;
    if (aligned.length % 2 !== 0) {
        const blankIndex = aligned.findIndex(
            (page, i) =>
                i > 0 &&
                i < aligned.length - 1 &&
                isBlankPage(page) &&
                !needsSpreadBlank(aligned, i, 1),
        );
        if (blankIndex !== -1) aligned.splice(blankIndex, 1);
    }
    const updated = normalizeBookPages(aligned);
    if (updated.length > MAX_PRINT_PAGES) return unchanged;
    return { pages: updated, spreadPaddingCount };
}

export function reorderBookPages(
    pages: BookPage[],
    fromIndex: number,
    toIndex: number,
): BookPageEdit {
    const unchanged = { pages, spreadPaddingCount: 0 };
    const lastIndex = pages.length - 1;
    if (
        fromIndex <= 0 ||
        fromIndex >= lastIndex ||
        toIndex <= 0 ||
        toIndex >= lastIndex
    )
        return unchanged;
    const from = fullSpreadRange(pages, fromIndex);
    const to = fullSpreadRange(pages, toIndex);
    if (from.start === to.start) return unchanged;
    const moved = pages.slice(from.start, from.end + 1);
    const remaining = pages.filter((_, i) => i < from.start || i > from.end);
    const target = from.start < to.start ? to.end + 1 - moved.length : to.start;
    remaining.splice(target, 0, ...moved);
    const aligned = alignFullSpreads(remaining);
    const updated = normalizeBookPages(aligned);
    if (updated.length > MAX_PRINT_PAGES) return unchanged;
    return {
        pages: updated,
        spreadPaddingCount:
            aligned.length > remaining.length
                ? updated.length - remaining.length
                : 0,
    };
}
