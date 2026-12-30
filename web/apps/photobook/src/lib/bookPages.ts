import { isBlankPage } from "ente-photobook/bookPages";
import type { PageContent } from "ente-photobook/layoutWasm";
import type { BookPage } from "./types";

export * from "ente-photobook/bookPages";

export function pageContent(page: BookPage): PageContent {
    const spread = page.slots[0]?.spread;
    if (spread) return { spread: spread.side };
    if (page.slots.some((slot) => slot.photoId)) return { photo: page.margin };
    return isBlankPage(page) ? "blank" : "other";
}
