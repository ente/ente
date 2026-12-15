import { spreads, type PageSide } from "ente-photobook-layout-wasm";

type SpreadPageRef = number | "printer-blank" | null;

export interface Spread {
    left: SpreadPageRef;
    right: SpreadPageRef;
}

const pageRef = (side: PageSide): SpreadPageRef =>
    typeof side === "string" ? "printer-blank" : (side ?? null);

export const getSpreads = (pageCount: number): Spread[] =>
    spreads(pageCount).map(({ left, right }) => ({
        left: pageRef(left),
        right: pageRef(right),
    }));

export function getSpreadPageIndices(spread: Spread): number[] {
    return [spread.left, spread.right].filter(
        (page): page is number => typeof page === "number",
    );
}

export function getSpreadLabel(
    spread: Spread | undefined,
    pageCount: number,
): string {
    if (!spread) return "";
    const indices = getSpreadPageIndices(spread);
    if (indices.length === 0) return "Blank pages";
    if (indices.includes(0)) return "Cover";
    if (indices.includes(pageCount - 1)) return "Back cover";
    return indices.join("–");
}

export function getFlipPages(
    pageCount: number,
): { pageIndex: number | null; spreadIndex: number }[] {
    return getSpreads(pageCount).flatMap((spread, spreadIndex) =>
        [spread.left, spread.right]
            .filter((page) => page !== null)
            .map((page) => ({
                pageIndex: typeof page === "number" ? page : null,
                spreadIndex,
            })),
    );
}

export function getFlipPageIndex(
    pageCount: number,
    pageIndex: number,
): number | null {
    if (!Number.isInteger(pageIndex) || pageIndex < 0 || pageIndex >= pageCount)
        return null;
    const index = getFlipPages(pageCount).findIndex(
        (page) => page.pageIndex === pageIndex,
    );
    return index < 0 ? null : index;
}
