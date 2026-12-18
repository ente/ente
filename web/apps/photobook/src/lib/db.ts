import log from "ente-base/log";
import { openDB, type DBSchema } from "idb";
import type { CheckedDeliveryDestination } from "./checkout";
import type { AppView, BookState, Photo } from "./types";

interface Metadata {
    bookState: BookState;
    photos: Photo[];
    appView: AppView;
    deliveryDestination: CheckedDeliveryDestination | null;
}

interface PhotobookDBSchema extends DBSchema {
    photo_blobs: { key: string; value: Blob };
    thumbnails: { key: string; value: Blob };
    previews: { key: string; value: Blob };
    metadata: { key: keyof Metadata; value: Metadata[keyof Metadata] };
}

let _photobookDB: ReturnType<typeof openPhotobookDB> | undefined;

const openPhotobookDB = async () => {
    const db = await openDB<PhotobookDBSchema>("photobook", 1, {
        upgrade(db) {
            db.createObjectStore("photo_blobs");
            db.createObjectStore("thumbnails");
            db.createObjectStore("previews");
            db.createObjectStore("metadata");
        },
        blocking() {
            db.close();
            _photobookDB = undefined;
        },
        blocked() {
            log.warn("Waiting for another tab to close the Photobook database");
        },
        terminated() {
            log.warn("The Photobook database connection was terminated");
            _photobookDB = undefined;
        },
    });
    return db;
};

const photobookDB = () => (_photobookDB ??= openPhotobookDB());

const getMetadata = async <K extends keyof Metadata>(key: K) => {
    const db = await photobookDB();
    return ((await db.get("metadata", key)) as Metadata[K] | undefined) ?? null;
};

export async function savedOriginalIDs() {
    const db = await photobookDB();
    return new Set(await db.getAllKeys("photo_blobs"));
}

export async function savePhotoBlob(id: string, blob: Blob): Promise<void> {
    const db = await photobookDB();
    await db.put("photo_blobs", blob, id);
}

export async function getPhotoBlob(id: string): Promise<Blob | null> {
    const db = await photobookDB();
    return (await db.get("photo_blobs", id)) ?? null;
}

export async function saveThumbnail(id: string, blob: Blob): Promise<void> {
    const db = await photobookDB();
    await db.put("thumbnails", blob, id);
}

export async function getThumbnail(id: string): Promise<Blob | null> {
    const db = await photobookDB();
    return (await db.get("thumbnails", id)) ?? null;
}

export async function savePreview(id: string, blob: Blob): Promise<void> {
    const db = await photobookDB();
    await db.put("previews", blob, id);
}

export async function getPreview(id: string): Promise<Blob | null> {
    const db = await photobookDB();
    return (await db.get("previews", id)) ?? null;
}

export const getBookState = () => getMetadata("bookState");
export const getPhotos = () => getMetadata("photos");
export const getAppView = () => getMetadata("appView");
export const getDeliveryDestination = () => getMetadata("deliveryDestination");

export class DraftReplacedError extends Error {}

export interface DraftPhoto {
    photo: Photo;
    thumbBlob: Blob;
    local?: { original: Blob; preview: Blob };
}

export async function writeDraft(
    expectedID: string | undefined,
    draft: Metadata | null,
    images?: DraftPhoto[],
) {
    const db = await photobookDB();
    const replace = !!images || !draft;
    const tx = db.transaction(
        replace
            ? ["photo_blobs", "thumbnails", "previews", "metadata"]
            : ["metadata"],
        "readwrite",
    );
    const metadata = tx.objectStore("metadata");
    const current = (await metadata.get("bookState")) as BookState | undefined;
    if (current?.draftID !== expectedID)
        throw new DraftReplacedError(
            "This photobook was replaced in another tab.",
        );
    const writes: Promise<unknown>[] = [tx.done];
    try {
        if (replace) {
            writes.push(tx.objectStore("photo_blobs").clear());
            writes.push(tx.objectStore("thumbnails").clear());
            writes.push(tx.objectStore("previews").clear());
            writes.push(metadata.clear());
        }
        if (draft) {
            writes.push(metadata.put(draft.bookState, "bookState"));
            writes.push(metadata.put(draft.photos, "photos"));
            writes.push(metadata.put(draft.appView, "appView"));
            writes.push(
                metadata.put(draft.deliveryDestination, "deliveryDestination"),
            );
            for (const { photo, thumbBlob, local } of images ?? []) {
                const { id } = photo;
                writes.push(tx.objectStore("thumbnails").put(thumbBlob, id));
                if (local) {
                    writes.push(
                        tx.objectStore("photo_blobs").put(local.original, id),
                    );
                    writes.push(
                        tx.objectStore("previews").put(local.preview, id),
                    );
                }
            }
        }
    } catch (error) {
        tx.abort();
        await Promise.allSettled(writes);
        throw error;
    }
    await Promise.all(writes);
}
