import { bookFormat } from "ente-photobook-layout-wasm";

export const format = bookFormat();
export const BOOK_SIZE_MM = format.sizeMm;
export const PRINT_SAFE_MARGIN_PCT = format.safeMargin;
export const COVER_INSET_PCT = format.coverInset;
export const MAX_PRINT_PAGES = format.maxPages;
export const MIN_PRINT_PAGES = format.minPages;
export const PRINT_BINDING_PRICES = {
    Layflat: format.layflatPrice,
    Softcover: format.softcoverPrice,
};
export type PrintBinding = keyof typeof PRINT_BINDING_PRICES;
export const MAX_DISPLAY_PAGE_SIZE = Math.floor((BOOK_SIZE_MM / 25.4) * 96);
