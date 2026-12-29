import { format, MAX_PRINT_PAGES } from "./bookFormats";
import { makeBlankPage } from "./bookPages";
import {
    getMaxAutoLayoutPhotos,
    layoutPages,
    selectedIndices,
    type Frame,
} from "./layoutWasm";
import type { BookPage, PageMargin, Photo, PhotoSlot } from "./types";
export type { PageMargin } from "./types";

export {
    chooseBestVariantKey,
    defaultVariantKeyForCount,
    getMaxAutoLayoutPhotos,
    type Variant as LayoutVariant,
    type Frame as SlotPosition,
} from "./layoutWasm";

const variants = new Map(format.variants.map((v) => [v.key, v]));

export const getMirrorVariant = (key: string) => variants.get(key)?.mirror;

export const getVariantsForCount = (count: number, isFrontCover = false) =>
    format.variants.filter(
        (v) =>
            v.frames.length === count &&
            !v.mirrored &&
            (isFrontCover || !v.coverOnly),
    );

export function getVariantPreview(
    key: string,
    margin: PageMargin = "standard",
) {
    const frames = variants.get(key)?.frames ?? [];
    if (margin === "standard") return frames;
    const inset = marginInset(margin);
    if (frames.length === 1) {
        const size = 100 - 2 * inset;
        return [{ x: inset, y: inset, width: size, height: size }];
    }
    return resizeFrames(frames, "standard", margin);
}

const marginInset = (margin: PageMargin) =>
    margin === "standard"
        ? format.margin
        : margin === "narrow"
          ? format.safeMargin
          : 0;

export function resizeFrames(
    frames: Frame[],
    from: PageMargin,
    to: PageMargin,
) {
    const base = marginInset(from);
    const inset = marginInset(to);
    const scale = (gap: number) =>
        (100 - 2 * inset + gap) / (100 - 2 * base + gap);
    const sx = scale(format.hGap);
    const sy = scale(format.vGap);
    return frames.map(({ x, y, width, height }) => ({
        x: inset + (x - base) * sx,
        y: inset + (y - base) * sy,
        width: (width + format.hGap) * sx - format.hGap,
        height: (height + format.vGap) * sy - format.vGap,
    }));
}

export function applyVariant(
    key: string,
    photoIds: string[],
    margin?: PageMargin,
): PhotoSlot[] {
    return getVariantPreview(key, margin).map((frame, i) => ({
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
