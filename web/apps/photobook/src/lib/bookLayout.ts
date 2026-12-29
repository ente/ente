import { arrangeBook } from "ente-photobook/layoutWasm";
import { makeBlankPage } from "./bookPages";
import { getVariantPreview, resizeFrames, type PageMargin } from "./layouts";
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

export function arrangeBookPages(
    pages: BookPage[],
    photos: Photo[],
    density: PhotosPerPage,
    defaultPageMargin: PageMargin = "standard",
) {
    const eligiblePhotos = photos.filter(
        (photo) => photo.source !== "ente" || photo.originalStatus !== "failed",
    );
    const indices = new Map(eligiblePhotos.map((photo, i) => [photo.id, i]));
    const placements = new Map<string, PhotoSlot>();
    const existing = pages.map((page) => {
        const photoIndices = [];
        for (const slot of page.slots) {
            if (!slot.photoId) continue;
            placements.set(slot.photoId, slot);
            photoIndices.push(indices.get(slot.photoId));
        }
        return {
            photoIndices,
            hasText: hasText(page),
            spread: page.slots[0]?.spread?.side,
        };
    });
    const plan = arrangeBook(
        eligiblePhotos,
        existing,
        density === "auto" ? undefined : density,
    );
    const { inherited } = getBookMargins(pages, defaultPageMargin);
    const arranged = plan.pages.map<BookPage>(({ original, layout }) => {
        const page =
            original === undefined ? makeBlankPage() : pages[original]!;
        if (!layout) return page;
        if (!layout.variant)
            return page.slots.length
                ? { ...page, slots: [], layoutVariant: undefined }
                : page;
        const ids = layout.photoIndices.map((i) => eligiblePhotos[i]!.id);
        if (
            page.layoutVariant === layout.variant &&
            page.slots.length === ids.length &&
            page.slots.every((slot, i) => slot.photoId === ids[i])
        )
            return page;
        const margin = hasPhotos(page)
            ? (page.margin ?? "standard")
            : inherited;
        const frames = getVariantPreview(layout.variant, margin);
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
        return { ...page, slots, layoutVariant: layout.variant, margin };
    });
    const unchanged =
        arranged.length === pages.length &&
        arranged.every((page, i) => page === pages[i]);
    return { pages: unchanged ? pages : arranged, unused: plan.unused };
}
