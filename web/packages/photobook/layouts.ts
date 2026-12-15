import {
    getMaxAutoLayoutPhotos,
    layoutPages,
    selectedIndices,
} from "ente-photobook-layout-wasm";
import { format, MAX_PRINT_PAGES } from "./bookFormats";
import { makeBlankPage } from "./bookPages";
import type { BookPage, Photo, PhotoSlot } from "./types";

export {
    chooseBestVariantKey,
    defaultVariantKeyForCount,
    getMaxAutoLayoutPhotos,
    type Variant as LayoutVariant,
    type Frame as SlotPosition,
} from "ente-photobook-layout-wasm";

const variants = new Map(format.variants.map((v) => [v.key, v]));

export const getMirrorVariant = (key: string) => variants.get(key)?.mirror;

export const getVariantsForCount = (count: number, isFrontCover = false) =>
    format.variants.filter(
        (v) =>
            v.frames.length === count &&
            !v.mirrored &&
            (isFrontCover || !v.coverOnly),
    );

export const getVariantPreview = (key: string) =>
    variants.get(key)?.frames ?? [];

export function applyVariant(key: string, photoIds: string[]): PhotoSlot[] {
    return getVariantPreview(key).map((frame, i) => ({
        ...frame,
        id: crypto.randomUUID(),
        photoId: photoIds[i]!,
        cropX: 0.5,
        cropY: 0.5,
        cropZoom: 1,
    }));
}

export function getCaptionZones(page: BookPage) {
    if (!page.slots.length)
        return { topPct: format.margin, bottomPct: format.margin };
    return {
        topPct: Math.min(...page.slots.map((s) => s.y)),
        bottomPct: 100 - Math.max(...page.slots.map((s) => s.y + s.height)),
    };
}

export const MAX_AUTO_LAYOUT_PHOTOS = getMaxAutoLayoutPhotos(MAX_PRINT_PAGES);

export const selectLayoutPhotos = (photos: Photo[]) =>
    Array.from(selectedIndices(photos), (index) => photos[index]!);

function bookPages(photos: Photo[], forImport: boolean) {
    return layoutPages(photos, forImport).map(({ variant, photoIndices }) => {
        const page = makeBlankPage();
        if (variant) {
            page.layoutVariant = variant;
            page.slots = applyVariant(
                variant,
                photoIndices.map((i) => photos[i]!.id),
            );
        }
        return page;
    });
}

export const generateAutoLayout = (photos: Photo[]) => bookPages(photos, false);
export const createImportedBookPages = (photos: Photo[]) =>
    bookPages(photos, true);
