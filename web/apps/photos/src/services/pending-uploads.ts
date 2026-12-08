import { ensureAuthenticatedSession } from "@/services/authenticated-session";
import log from "ente-base/log";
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
    collectionID: number,
    collectionKey: string,
): Promise<EnteFile[]> => {
    const items = await pendingCollectionFiles(
        await ensureAuthenticatedSession(),
        collectionID,
    );
    const files = await Promise.all(
        items.map(async (item) => {
            try {
                return await decryptRemoteFile(
                    RemoteEnteFile.parse(item),
                    collectionKey,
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
