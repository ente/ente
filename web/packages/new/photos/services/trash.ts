import { authenticatedRequestHeaders, ensureOk } from "ente-base/http";
import { apiURL } from "ente-base/origins";
import type { Collection } from "ente-media/collection";
import {
    decryptRemoteFile,
    RemoteEnteFile,
    type EnteFile,
} from "ente-media/file";
import { fileCreationTime } from "ente-media/file-metadata";
import { z } from "zod";
import { collectionDecryptionError, getCollectionByID } from "./collection";
import {
    saveCollectionFiles,
    savedCollectionFiles,
    savedTrashItemCollectionKeys,
    savedTrashItems,
    savedTrashLastUpdatedAt,
    saveTrashItemCollectionKeys,
    saveTrashItems,
    saveTrashLastUpdatedAt,
} from "./photos-fdb";

export interface TrashItem {
    file: EnteFile;
    // Both timestamps use epoch microseconds.
    updatedAt: number;
    deleteBy: number;
}

const RemoteTrashItem = z.looseObject({
    file: RemoteEnteFile,
    isDeleted: z.boolean(),
    isRestored: z.boolean(),
    updatedAt: z.number(),
    deleteBy: z.number(),
});

type RemoteTrashItem = z.infer<typeof RemoteTrashItem>;

export const pullTrash = async (
    collections: Collection[],
    onSetTrashedItems: ((trashItems: TrashItem[]) => void) | undefined,
    onPruneDeletedFileIDs: (deletedFileIDs: Set<number>) => Promise<void>,
    onSetCollectionFiles?: (files: EnteFile[]) => void,
): Promise<boolean> => {
    // Trash can outlive its collection, so persist every key still in use here.
    const collectionKeyByID = new Map(collections.map((c) => [c.id, c.key]));
    const trashItemCollectionKeys = await savedTrashItemCollectionKeys();
    for (const { id, key } of trashItemCollectionKeys) {
        collectionKeyByID.set(id, key);
    }

    const trashItemsByID = new Map(
        (await savedTrashItems()).map((t) => [t.file.id, t]),
    );
    let sinceTime = (await savedTrashLastUpdatedAt()) ?? 0;
    let didPruneCollectionFiles = false;

    while (true) {
        const { diff, hasMore } = await getTrashDiff(sinceTime);
        if (!diff.length) break;

        const deletedFileIDs = new Set<number>();
        const staleActiveFileIDs = new Set<number>();
        const prevSinceTime = sinceTime;
        for (const change of diff) {
            sinceTime = Math.max(sinceTime, change.updatedAt);
            const fileID = change.file.id;
            if (change.isDeleted) {
                deletedFileIDs.add(fileID);
                trashItemsByID.delete(fileID);
                staleActiveFileIDs.add(fileID);
            } else if (change.isRestored) {
                trashItemsByID.delete(fileID);
                staleActiveFileIDs.delete(fileID);
            } else {
                const collectionID = change.file.collectionID;
                let collectionKey = collectionKeyByID.get(collectionID);
                if (!collectionKey) {
                    const collection = await getCollectionByID(collectionID);
                    collectionKey = collection.key;
                    collectionKeyByID.set(collectionID, collectionKey);
                    trashItemCollectionKeys.push({
                        id: collectionID,
                        key: collectionKey,
                    });
                    await saveTrashItemCollectionKeys(trashItemCollectionKeys);
                }
                trashItemsByID.set(fileID, {
                    ...change,
                    file: await decryptRemoteFile(
                        change.file,
                        collectionKey,
                    ).catch((e: unknown) => {
                        throw collectionDecryptionError(collectionID, e);
                    }),
                });
                staleActiveFileIDs.add(fileID);
            }
        }

        const trashItems = [...trashItemsByID.values()];
        await saveTrashItems(trashItems);
        let updatedCollectionFiles: EnteFile[] | undefined;
        if (staleActiveFileIDs.size) {
            // Self-heal stale active rows if a collection delete tombstone was missed.
            const savedFiles = await savedCollectionFiles();
            const remaining = savedFiles.filter(
                (f) => !staleActiveFileIDs.has(f.id),
            );
            if (remaining.length !== savedFiles.length) {
                await saveCollectionFiles(remaining);
                updatedCollectionFiles = remaining;
                didPruneCollectionFiles = true;
            }
        }
        if (deletedFileIDs.size) await onPruneDeletedFileIDs(deletedFileIDs);
        await saveTrashLastUpdatedAt(sinceTime);
        onSetTrashedItems?.(trashItems);
        if (updatedCollectionFiles) {
            onSetCollectionFiles?.(updatedCollectionFiles);
        }
        if (!hasMore || sinceTime <= prevSinceTime) break;
    }

    const trashCollectionIDs = new Set(
        [...trashItemsByID.values()].map((item) => item.file.collectionID),
    );
    await saveTrashItemCollectionKeys(
        [...collectionKeyByID.entries()]
            .filter(([id]) => trashCollectionIDs.has(id))
            .map(([id, key]) => ({ id, key })),
    );
    return didPruneCollectionFiles;
};

const TrashDiffResponse = z.object({
    diff: RemoteTrashItem.array(),
    hasMore: z.boolean(),
});

const getTrashDiff = async (sinceTime: number) => {
    const res = await fetch(await apiURL("/trash/v2/diff", { sinceTime }), {
        headers: await authenticatedRequestHeaders(),
    });
    ensureOk(res);
    return TrashDiffResponse.parse(await res.json());
};

export const sortTrashItems = (trashItems: TrashItem[]) =>
    trashItems.sort((a, b) => {
        if (a.deleteBy == b.deleteBy) {
            const af = a.file;
            const bf = b.file;
            const at = fileCreationTime(af);
            const bt = fileCreationTime(bf);
            return at == bt
                ? bf.metadata.modificationTime - af.metadata.modificationTime
                : bt - at;
        }
        return b.deleteBy - a.deleteBy;
    });

export const savedTrashItemFileIDs = () =>
    savedTrashItems().then((items) => new Set(items.map((f) => f.file.id)));

export const emptyTrash = async () => {
    await postTrashEmpty((await savedTrashLastUpdatedAt()) ?? 0);
    await saveTrashItems([]);
};

// The cutoff protects files trashed after this client's last pull.
const postTrashEmpty = async (lastUpdatedAt: number) =>
    ensureOk(
        await fetch(await apiURL("/trash/empty"), {
            method: "POST",
            headers: await authenticatedRequestHeaders(),
            body: JSON.stringify({ lastUpdatedAt }),
        }),
    );
