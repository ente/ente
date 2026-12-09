import { appendCollectionKeyToShareURL } from "ente-gallery/services/share";
import type { Collection, PublicURL } from "ente-media/collection";
import { ensureCollectionKeyShareable } from "ente-new/photos/services/collection";
import { useEffect, useMemo, useState } from "react";

export const usePublicLinkURL = (
    collection: Pick<
        Collection,
        "id" | "key" | "encryptedName" | "nameDecryptionNonce"
    >,
    publicURL: PublicURL | undefined,
    customDomain?: string,
) => {
    const url = publicURL?.url;
    const { id, key, encryptedName, nameDecryptionNonce } = collection;
    const input = useMemo(
        () => ({
            id,
            key,
            encryptedName,
            nameDecryptionNonce,
            url,
            customDomain,
        }),
        [id, key, encryptedName, nameDecryptionNonce, url, customDomain],
    );
    const [result, setResult] = useState<
        | { input: typeof input; resolvedURL?: string; error?: unknown }
        | undefined
    >();

    useEffect(() => {
        const { url } = input;
        if (!url) return;
        let cancelled = false;

        void ensureCollectionKeyShareable(input)
            .then(() => appendCollectionKeyToShareURL(url, input.key))
            .then((url) => {
                if (input.customDomain) {
                    const customURL = new URL(url);
                    customURL.host = input.customDomain;
                    url = customURL.href;
                }
                if (!cancelled) setResult({ input, resolvedURL: url });
            })
            .catch((error: unknown) => {
                if (!cancelled) setResult({ input, error });
            });

        return () => {
            cancelled = true;
        };
    }, [input]);

    const currentResult = result?.input === input ? result : undefined;
    return {
        resolvedURL: currentResult?.resolvedURL,
        isLoading: Boolean(url) && !currentResult,
        error: currentResult?.error,
    };
};
