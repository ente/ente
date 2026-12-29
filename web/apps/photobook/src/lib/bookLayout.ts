import { arrangeInterior, layoutPages } from "ente-photobook/layoutWasm";
import { isBlankPage, makeBlankPage } from "./bookPages";
import { alignFullSpreads } from "./fullSpread";
import { getVariantPreview, resizeFrames, type PageMargin } from "./layouts";
import { MIN_PRINT_PAGES } from "./printProducts";
import type { BookPage, Photo, PhotoSlot, PhotosPerPage } from "./types";

const hasPhotos = (page: BookPage) => page.slots.some((slot) => slot.photoId);
const hasText = (page: BookPage) =>
    !!(
        page.topCaption ||
        page.bottomCaption ||
        page.centerText ||
        page.textBlocks.length
    );

export function getBookMargins(
    pages: BookPage[],
    fallback: PageMargin = "standard",
) {
    let shared: PageMargin | undefined;
    for (let index = 1; index < pages.length - 1; index++) {
        const page = pages[index]!;
        if (page.slots[0]?.spread || !hasPhotos(page)) continue;
        const margin = page.margin ?? "standard";
        if (shared && margin !== shared)
            return { checked: undefined, inherited: fallback };
        shared = margin;
    }
    const margin = shared ?? fallback;
    return { checked: margin, inherited: margin };
}

export function applyBookMargins(
    pages: BookPage[],
    margin: PageMargin,
    scope: "all" | "empty" = "all",
) {
    let updated = pages;
    for (let index = 1; index < pages.length - 1; index++) {
        const page = pages[index]!;
        const from = page.margin ?? "standard";
        if (
            page.slots[0]?.spread ||
            (scope === "empty" && hasPhotos(page)) ||
            from === margin
        )
            continue;
        if (updated === pages) updated = [...pages];
        if (!page.slots.length) {
            updated[index] = { ...page, margin };
            continue;
        }
        const variantFrames = getVariantPreview(
            page.layoutVariant ?? "",
            margin,
        );
        const frames =
            variantFrames.length === page.slots.length
                ? variantFrames
                : resizeFrames(page.slots, from, margin);
        updated[index] = {
            ...page,
            margin,
            slots: page.slots.map((slot, i) => ({ ...slot, ...frames[i]! })),
        };
    }
    return updated;
}

function planGroups(
    photos: Photo[],
    candidates: Photo[],
    density: PhotosPerPage,
    fixedPages: number,
    coverId?: string | null,
) {
    if (density === "auto" && fixedPages === 2 && coverId) {
        const [cover, ...interior] = layoutPages(photos, true);
        if (cover && photos[cover.photoIndices[0]!]!.id === coverId)
            return {
                source: photos,
                groups: interior.filter((group) => group.variant),
            };
    }
    return {
        source: candidates,
        groups: arrangeInterior(
            candidates,
            density === "auto" ? undefined : density,
            fixedPages,
        ),
    };
}

export function arrangeBookPages(
    pages: BookPage[],
    photos: Photo[],
    density: PhotosPerPage,
    defaultPageMargin: PageMargin = "standard",
) {
    const eligiblePhotos = photos.filter(
        (photo) => photo.source !== "ente" || photo.originalStatus !== "failed",
    );
    if (!pages.length) return { pages, unused: eligiblePhotos.length };
    const { inherited } = getBookMargins(pages, defaultPageMargin);
    const fixed = new Set<BookPage>();
    const fixedPhotoIds = new Set<string>();
    const placements = new Map<string, PhotoSlot>();
    for (const [index, page] of pages.entries()) {
        const keep =
            index === 0 ||
            index === pages.length - 1 ||
            !!page.slots[0]?.spread ||
            (!hasPhotos(page) && hasText(page));
        if (keep) fixed.add(page);
        for (const slot of page.slots) {
            if (!slot.photoId) continue;
            if (keep) fixedPhotoIds.add(slot.photoId);
            else placements.set(slot.photoId, slot);
        }
    }
    const candidates = eligiblePhotos.filter(
        (photo) => !fixedPhotoIds.has(photo.id),
    );
    const editable = pages.filter((page) => !fixed.has(page));
    let reserved = fixed.size;
    let plan;
    for (;;) {
        plan = planGroups(
            eligiblePhotos,
            candidates,
            density,
            reserved,
            pages[0]!.slots[0]?.photoId,
        );
        if (density !== "auto") break;
        const photoPageCount = plan.groups.filter(
            (group) => group.variant,
        ).length;
        const textOnlyCount = editable
            .slice(photoPageCount)
            .filter(hasText).length;
        if (fixed.size + textOnlyCount <= reserved) break;
        reserved = fixed.size + textOnlyCount;
    }
    const { source, groups } = plan;
    const destinations = [
        ...pages.slice(0, -1),
        ...Array.from(
            { length: Math.max(0, groups.length - editable.length) },
            makeBlankPage,
        ),
    ];
    let nextGroup = 0;
    let placed = 0;
    const filled = destinations.map((page) => {
        if (fixed.has(page)) return page;
        const group = groups[nextGroup++];
        if (!group?.variant)
            return page.slots.length
                ? { ...page, slots: [], layoutVariant: undefined }
                : page;
        const ids = group.photoIndices.map((i) => source[i]!.id);
        placed += ids.length;
        if (
            page.layoutVariant === group.variant &&
            page.slots.length === ids.length &&
            page.slots.every((slot, i) => slot.photoId === ids[i])
        )
            return page;
        const margin = hasPhotos(page)
            ? (page.margin ?? "standard")
            : inherited;
        const frames = getVariantPreview(group.variant, margin);
        const slots = ids.map((id, i) => {
            const slot = placements.get(id) ?? {
                id: crypto.randomUUID(),
                photoId: id,
                cropX: 0.5,
                cropY: 0.5,
                cropZoom: 1,
            };
            return { ...slot, ...frames[i]! };
        });
        return { ...page, slots, layoutVariant: group.variant, margin };
    });
    const blanks = filled.slice(1).filter(isBlankPage);
    const takeBlank = () => blanks.shift() ?? makeBlankPage();
    const arranged = alignFullSpreads(
        filled.filter((page, i) => i === 0 || !isBlankPage(page)),
        takeBlank,
    );
    const required = Math.max(MIN_PRINT_PAGES, arranged.length + 1);
    const pageCount = required + (required % 2);
    while (arranged.length < pageCount - 1) arranged.push(takeBlank());
    arranged.push(pages.at(-1)!);
    const unchanged =
        arranged.length === pages.length &&
        arranged.every((page, i) => page === pages[i]);
    return {
        pages: unchanged ? pages : arranged,
        unused: candidates.length - placed,
    };
}
