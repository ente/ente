import { isDesktop } from "ente-base/app";
import { encryptBox, generateKey } from "ente-base/crypto";
import { authenticatedRequestHeaders, ensureOk } from "ente-base/http";
import { apiOrigin, apiURL } from "ente-base/origins";
import type { Collection } from "ente-media/collection";
import { ensureCollectionKeyShareable } from "ente-new/photos/services/collection";
import { openURL } from "ente-new/photos/utils/web";
import { z } from "zod";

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
        await ensureCollectionKeyShareable(collection);
        const key = await generateKey();
        const box = await encryptBox(collection.key, key);
        const response = await fetch(await apiURL("/photobook/import"), {
            method: "POST",
            headers: await authenticatedRequestHeaders(),
            body: JSON.stringify({
                collectionID: collection.id,
                encryptedKey: box.encryptedData,
                keyDecryptionNonce: box.nonce,
            }),
        });
        ensureOk(response);
        const { code } = z
            .object({ code: z.string() })
            .parse(await response.json());
        const url = `${appURL}#${new URLSearchParams({ code, key })}`;
        if (isDesktop) openURL(url);
        else (tab ?? window).location.replace(url);
    } catch (error) {
        tab?.close();
        throw error;
    }
};
