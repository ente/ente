import { ensureAuthenticatedSession } from "@/services/authenticated-session";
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
    const files = RemoteEnteFile.array().parse(
        await pendingCollectionFiles(
            await ensureAuthenticatedSession(),
            collection.id,
        ),
    );
    return Promise.all(files.map((f) => decryptRemoteFile(f, collection.key)));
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
