import { ensureAuthenticatedSession } from "@/services/authenticated-session";
import log from "ente-base/log";
import {
    enteFileFromDecryptedRemoteFile,
    RemoteEnteFile,
    type EnteFile,
} from "ente-media/file";
import {
    pendingCollectionFiles,
    reviewPendingCollectionFiles,
} from "ente-photos-wasm";
import { z } from "zod";

const PendingFile = z.object({
    file: RemoteEnteFile,
    key: z.string(),
    metadata: z.unknown(),
    magicMetadata: z.unknown(),
    pubMagicMetadata: z.unknown(),
});

export const pendingUploads = async (
    collectionID: number,
    collectionKey: string,
): Promise<EnteFile[]> => {
    const { files, unreadableFileIDs } = await pendingCollectionFiles(
        await ensureAuthenticatedSession(),
        collectionID,
        collectionKey,
    );
    if (unreadableFileIDs.length)
        log.warn("Skipping unreadable pending uploads", unreadableFileIDs);
    return files.flatMap((item) => {
        try {
            return [enteFileFromDecryptedRemoteFile(PendingFile.parse(item))];
        } catch (e) {
            log.error("Skipping unreadable pending upload", e);
            return [];
        }
    });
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
