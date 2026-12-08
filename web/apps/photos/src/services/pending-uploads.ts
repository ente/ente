import { ensureAuthenticatedSession } from "@/services/authenticated-session";
import log from "ente-base/log";
import type { Collection } from "ente-media/collection";
import {
    decryptRemoteFile,
    RemoteEnteFile,
    type EnteFile,
} from "ente-media/file";
import {
    pendingCollectionFiles,
    reviewPendingCollectionFiles,
} from "ente-photos-wasm";

export const pendingUploads = async (
    collection: Collection,
): Promise<EnteFile[]> => {
    const items = await pendingCollectionFiles(
        await ensureAuthenticatedSession(),
        collection.id,
    );
    const files = await Promise.all(
        items.map(async (item) => {
            try {
                return await decryptRemoteFile(
                    RemoteEnteFile.parse(item),
                    collection.key,
                );
            } catch (e) {
                log.error("Skipping unreadable pending upload", e);
                return undefined;
            }
        }),
    );
    return files.filter((f) => f !== undefined);
};

export const reviewPendingUploads = async (
    collectionID: number,
    review: "approve" | "reject",
    fileIDs: number[],
) =>
    reviewPendingCollectionFiles(
        await ensureAuthenticatedSession(),
        collectionID,
        review,
        fileIDs,
    );
