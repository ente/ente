import { loadPhotobookLayout } from "ente-photobook-layout-wasm";

export type {
    Frame,
    LayoutPhoto,
    PageSide,
    Variant,
} from "ente-photobook-layout-wasm";

export const {
    albumEntry,
    bookFormat,
    chooseBestVariantKey,
    currencyForCountry,
    defaultVariantKeyForCount,
    getMaxAutoLayoutPhotos,
    imageMimeType,
    isSupportedImage,
    layoutPages,
    orderedIndices,
    selectedIndices,
    spreads,
} = await loadPhotobookLayout();
