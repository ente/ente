import { makeBlankPage } from "./bookPages";
import type { BookPage, PhotoSlot } from "./types";

export function canFillSpread(pages: BookPage[], pageId: string) {
    const index = pages.findIndex((page) => page.id === pageId);
    if (index < 2 || index >= pages.length - 1) return false;
    const page = pages[index]!;
    if (page.slots[0]?.spread) return true;
    const facingIndex = index % 2 === 0 ? index + 1 : index - 1;
    if (facingIndex >= pages.length - 1) return false;
    const facing = pages[facingIndex]!;
    return (
        page.slots.filter((slot) => slot.photoId).length === 1 &&
        !facing.slots.some((slot) => slot.photoId) &&
        facing.textBlocks.length === 0 &&
        !facing.topCaption &&
        !facing.bottomCaption &&
        !facing.centerText
    );
}

export function fillSpread(pages: BookPage[], pageId: string): BookPage[] {
    if (!canFillSpread(pages, pageId)) return pages;
    const index = pages.findIndex((page) => page.id === pageId);
    const source = pages[index]!;
    if (source.slots[0]?.spread) return pages;
    const slot = source.slots.find((slot) => slot.photoId)!;
    const left = index % 2 === 0 ? index : index - 1;
    return pages.map((page, i) =>
        i === left || i === left + 1
            ? {
                  ...page,
                  layoutVariant: "1-spread",
                  slots: [
                      {
                          ...slot,
                          id:
                              page.id === pageId
                                  ? slot.id
                                  : crypto.randomUUID(),
                          x: 0,
                          y: 0,
                          width: 100,
                          height: 100,
                          cropX: 0.5,
                          cropY: 0.5,
                          cropZoom: 1,
                          spread: {
                              sourcePageId: pageId,
                              side: i === left ? "left" : "right",
                          },
                      },
                  ],
              }
            : page,
    );
}

export function splitFullSpread(pages: BookPage[], pageId: string): BookPage[] {
    const sourceId = pages.find((page) => page.id === pageId)?.slots[0]?.spread
        ?.sourcePageId;
    if (!sourceId) return pages;
    return pages.map((page) => {
        if (page.slots[0]?.spread?.sourcePageId !== sourceId) return page;
        return page.id === sourceId
            ? {
                  ...page,
                  layoutVariant: "1-full",
                  slots: [{ ...page.slots[0], spread: undefined }],
              }
            : { ...page, layoutVariant: undefined, slots: [] };
    });
}

export function updatePhotoSlot(
    pages: BookPage[],
    pageId: string,
    slotId: string,
    updates: Partial<PhotoSlot>,
): BookPage[] {
    const source = pages
        .find((page) => page.id === pageId)
        ?.slots.find((slot) => slot.id === slotId);
    return pages.map((page) => {
        const linked =
            source?.spread &&
            page.slots[0]?.spread?.sourcePageId === source.spread.sourcePageId;
        if (page.id !== pageId && !linked) return page;
        return {
            ...page,
            slots: page.slots.map((slot) =>
                slot.id === slotId || linked ? { ...slot, ...updates } : slot,
            ),
        };
    });
}

export function fullSpreadRange(pages: BookPage[], index: number) {
    const spread = pages[index]?.slots[0]?.spread;
    const start = spread?.side === "right" ? index - 1 : index;
    return { start, end: spread ? start + 1 : index };
}

export function needsSpreadBlank(
    pages: BookPage[],
    insertionIndex: number,
    count: number,
) {
    return (
        count % 2 !== 0 &&
        pages.slice(insertionIndex).some((page) => page.slots[0]?.spread)
    );
}

export function alignFullSpreads(pages: BookPage[]): BookPage[] {
    const aligned: BookPage[] = [];
    for (const page of pages) {
        if (page.slots[0]?.spread?.side === "left" && aligned.length % 2 !== 0)
            aligned.push(makeBlankPage());
        aligned.push(page);
    }
    return aligned.length === pages.length ? pages : aligned;
}
