import { isDesktop } from "ente-base/app";
import { apiOrigin } from "ente-base/origins";
import type { Collection } from "ente-media/collection";
import { createPhotobookImportLink } from "ente-new/photos/services/collection";
import { openURL } from "ente-new/photos/utils/web";

export const photobookAppURL = async () => {
    const origin =
        new URL(await apiOrigin()).origin === "https://api.ente.com"
            ? "https://photobook.ente.com"
            : process.env.NEXT_PUBLIC_PHOTOBOOK_ORIGIN;
    return origin ? new URL("/app", origin).href : undefined;
};

export const printPhotobook = async (
    collection: Collection,
    appURL: string,
) => {
    const tab = isDesktop ? null : window.open("about:blank", "_blank");
    if (tab) {
        tab.opener = null;
        tab.document.documentElement.style.backgroundColor = "#161616";
    }
    try {
        const url = await createPhotobookImportLink(collection, appURL);
        if (isDesktop) openURL(url);
        else (tab ?? window).location.replace(url);
    } catch (error) {
        tab?.close();
        throw error;
    }
};
