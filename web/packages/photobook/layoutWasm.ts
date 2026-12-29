import { loadPhotobookLayout } from "ente-photobook-layout-wasm";

export type {
    Frame,
    LayoutPhoto,
    PageSide,
    Variant,
} from "ente-photobook-layout-wasm";

export const {
    albumEntry,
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
    selectedIndices,
    spreads,
} = await loadPhotobookLayout();
