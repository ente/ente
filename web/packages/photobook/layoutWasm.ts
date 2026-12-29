import { loadPhotobookLayout } from "ente-photobook-layout-wasm";

export type {
    Frame,
    LayoutPhoto,
    PageSide,
    Variant,
} from "ente-photobook-layout-wasm";

export const {
    albumEntry,
    arrangeBook,
    arrangeInterior,
    bookFormat,
    chooseBestVariantKey,
    currencyForCountry,
    defaultVariantKeyForCount,
    flipPages,
    getMaxAutoLayoutPhotos,
    imageMimeType,
    isSupportedImage,
    layoutPages,
    orderedIndices,
    resizeFrames,
    selectedIndices,
    spreads,
    variantFrames,
} = await loadPhotobookLayout();
