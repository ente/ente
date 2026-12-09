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
    return files.flatMap(({ file, ...decrypted }) => {
        try {
            return [
                enteFileFromDecryptedRemoteFile({
                    file: RemoteEnteFile.parse(file),
                    ...decrypted,
                }),
            ];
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
