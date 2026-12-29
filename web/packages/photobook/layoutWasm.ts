import { loadPhotobookLayout } from "ente-photobook-layout-wasm";

export type {
    Frame,
    LayoutPhoto,
    PageContent,
    PageSide,
    Variant,
} from "ente-photobook-layout-wasm";

export const {
    albumEntry,
    arrangeBook,
    arrangeInterior,
    bookFormat,
    bookMargins,
    chooseBestVariantKey,
    currencyForCountry,
    defaultVariantKeyForCount,
    flipPages,
    getMaxAutoLayoutPhotos,
    imageMimeType,
    isSupportedImage,
    layoutPages,
    orderedIndices,
    pageDeleteRange,
    resizeFrames,
    selectedIndices,
    spreads,
    variantFrames,
} = await loadPhotobookLayout();
