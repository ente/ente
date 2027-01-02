import type { Collection } from "ente-media/collection";
import type { EnteFile } from "ente-media/file";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";

const {
    savedCollectionFiles,
    saveCollectionFiles,
    savedCollectionLastSyncTime,
    saveCollectionLastSyncTime,
    savedTrashItems,
    saveTrashItems,
    savedTrashLastUpdatedAt,
    saveTrashLastUpdatedAt,
    savedTrashItemCollectionKeys,
    saveTrashItemCollectionKeys,
    decryptRemoteFile,
} = vi.hoisted(() => ({
    savedCollectionFiles: vi.fn<() => Promise<EnteFile[]>>(),
    saveCollectionFiles: vi.fn<(files: EnteFile[]) => Promise<void>>(),
    savedCollectionLastSyncTime:
        vi.fn<(collection: Collection) => Promise<number | undefined>>(),
    saveCollectionLastSyncTime:
        vi.fn<(collection: Collection, time: number) => Promise<void>>(),
    savedTrashItems: vi.fn<() => Promise<unknown[]>>(),
    saveTrashItems: vi.fn<(items: unknown[]) => Promise<void>>(),
    savedTrashLastUpdatedAt: vi.fn<() => Promise<number | undefined>>(),
    saveTrashLastUpdatedAt: vi.fn<(time: number) => Promise<void>>(),
    savedTrashItemCollectionKeys: vi.fn<() => Promise<unknown[]>>(),
    saveTrashItemCollectionKeys: vi.fn<(keys: unknown[]) => Promise<void>>(),
    decryptRemoteFile: vi.fn(),
}));

vi.mock("ente-base/http", () => ({
    authenticatedRequestHeaders: () => Promise.resolve({}),
    ensureOk: (res: Response) => {
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
    },
}));
vi.mock("ente-base/origins", () => ({
    apiURL: (path: string, params?: Record<string, string | number>) => {
        if (!params) return Promise.resolve(path);
        const query = new URLSearchParams(
            Object.entries(params).map(([k, v]) => [k, String(v)]),
        );
        return Promise.resolve(`${path}?${query.toString()}`);
    },
}));
vi.mock("ente-media/file", async () => {
    const actual =
        await vi.importActual<typeof import("ente-media/file")>(
            "ente-media/file",
        );
    return { ...actual, decryptRemoteFile };
});
vi.mock("ente-new/photos/services/photos-fdb", () => ({
    savedCollectionFiles,
    saveCollectionFiles,
    savedCollectionLastSyncTime,
    saveCollectionLastSyncTime,
    savedTrashItems,
    saveTrashItems,
    savedTrashLastUpdatedAt,
    saveTrashLastUpdatedAt,
    savedTrashItemCollectionKeys,
    saveTrashItemCollectionKeys,
    removeCollectionIDLastSyncTime: vi.fn(),
    saveCollections: vi.fn(),
    saveCollectionsUpdationTime: vi.fn(),
    savedCollections: vi.fn(() => Promise.resolve([])),
    savedCollectionsUpdationTime: vi.fn(() => Promise.resolve(0)),
}));

import { pullCollectionFiles } from "ente-new/photos/services/collection";
import { pullTrash } from "ente-new/photos/services/trash";

const collection: Collection = {
    id: 10,
    name: "Camera",
    type: "folder",
    owner: { id: 1 },
    key: "col-key",
    sharees: [],
    publicURLs: [],
    updationTime: 200,
};

const makeFile = (id: number): EnteFile => ({
    id,
    collectionID: 10,
    ownerID: 1,
    key: `key-${id}`,
    file: { decryptionHeader: "" },
    thumbnail: { decryptionHeader: "" },
    updationTime: 100,
    metadata: {
        fileType: 0,
        title: `${id}.jpg`,
        creationTime: 1,
        modificationTime: 1,
    },
});

const remoteFile = (id: number, updationTime: number, isDeleted = false) => ({
    id,
    collectionID: 10,
    ownerID: 1,
    encryptedKey: "ek",
    keyDecryptionNonce: "nonce",
    file: { decryptionHeader: "fh" },
    thumbnail: { decryptionHeader: "th" },
    updationTime,
    isDeleted,
    metadata: { encryptedData: "-", decryptionHeader: "mh" },
});

const trashEntry = (id: number, updatedAt: number, isDeleted = false) => ({
    file: remoteFile(id, updatedAt),
    isDeleted,
    isRestored: false,
    updatedAt,
    deleteBy: 999,
});

const noop = () => Promise.resolve();
const diffResponse = (diff: unknown[], hasMore = false) =>
    new Response(JSON.stringify({ diff, hasMore }), { status: 200 });

const fetchMock = vi.fn<typeof fetch>();
let store: {
    files: EnteFile[];
    syncTimes: Map<number, number>;
    trash: unknown[];
    trashTime: number;
    trashKeys: unknown[];
};

beforeEach(() => {
    vi.resetAllMocks();
    vi.stubGlobal("fetch", fetchMock);
    store = {
        files: [],
        syncTimes: new Map(),
        trash: [],
        trashTime: 0,
        trashKeys: [],
    };
    savedCollectionFiles.mockImplementation(() => Promise.resolve(store.files));
    saveCollectionFiles.mockImplementation((files) => {
        store.files = files;
        return Promise.resolve();
    });
    savedCollectionLastSyncTime.mockImplementation((col) =>
        Promise.resolve(store.syncTimes.get(col.id)),
    );
    saveCollectionLastSyncTime.mockImplementation((col, time) => {
        store.syncTimes.set(col.id, time);
        return Promise.resolve();
    });
    savedTrashItems.mockImplementation(() => Promise.resolve(store.trash));
    saveTrashItems.mockImplementation((items) => {
        store.trash = items;
        return Promise.resolve();
    });
    savedTrashLastUpdatedAt.mockImplementation(() =>
        Promise.resolve(store.trashTime),
    );
    saveTrashLastUpdatedAt.mockImplementation((time) => {
        store.trashTime = time;
        return Promise.resolve();
    });
    savedTrashItemCollectionKeys.mockImplementation(() =>
        Promise.resolve(store.trashKeys),
    );
    saveTrashItemCollectionKeys.mockImplementation((keys) => {
        store.trashKeys = keys;
        return Promise.resolve();
    });
    decryptRemoteFile.mockImplementation((f: { id: number }) =>
        Promise.resolve(makeFile(f.id)),
    );
});

afterEach(() => vi.unstubAllGlobals());

describe("sync cursor monotonicity and trash self-healing", () => {
    test("keeps diff cursor ahead of stale collection metadata", async () => {
        store.files = [makeFile(1)];
        store.syncTimes.set(collection.id, 100);
        fetchMock.mockResolvedValue(diffResponse([remoteFile(1, 300, true)]));

        expect(await pullCollectionFiles([collection], undefined)).toBe(true);
        expect(store.files).toEqual([]);
        expect(store.syncTimes.get(collection.id)).toBe(300);
    });

    test("skips collections whose local cursor is ahead until remote advances", async () => {
        store.files = [makeFile(1)];
        store.syncTimes.set(collection.id, 250);

        expect(await pullCollectionFiles([collection], undefined)).toBe(false);
        expect(store.syncTimes.get(collection.id)).toBe(250);
        expect(store.files.map((f) => f.id)).toEqual([1]);

        fetchMock.mockResolvedValue(diffResponse([remoteFile(2, 300)]));
        expect(
            await pullCollectionFiles(
                [{ ...collection, updationTime: 300 }],
                undefined,
            ),
        ).toBe(true);
        expect(fetchMock).toHaveBeenCalledWith(
            expect.stringContaining("sinceTime=250"),
            expect.anything(),
        );
        expect(store.files.map((f) => f.id)).toEqual([1, 2]);
        expect(store.syncTimes.get(collection.id)).toBe(300);
    });

    test("does not advance to collection metadata when pagination stalls", async () => {
        store.files = [makeFile(1)];
        store.syncTimes.set(collection.id, 100);
        fetchMock.mockResolvedValue(diffResponse([remoteFile(2, 100)], true));

        expect(
            await pullCollectionFiles(
                [{ ...collection, updationTime: 500 }],
                undefined,
            ),
        ).toBe(true);
        expect(store.syncTimes.get(collection.id)).toBe(100);
    });

    test("prunes trashed and deleted files while keeping concurrent tab additions", async () => {
        store.files = [makeFile(1), makeFile(2), makeFile(3)];
        fetchMock.mockImplementationOnce(() => {
            store.files = [...store.files, makeFile(99)];
            return Promise.resolve(
                diffResponse([trashEntry(1, 250), trashEntry(2, 260, true)]),
            );
        });
        const onSetCollectionFiles = vi.fn();

        const pruned = await pullTrash(
            [collection],
            vi.fn(),
            vi.fn(() => Promise.resolve()),
            onSetCollectionFiles,
        );

        expect(pruned).toBe(true);
        expect(store.files.map((f) => f.id)).toEqual([3, 99]);
        expect(onSetCollectionFiles).toHaveBeenCalledWith([
            expect.objectContaining({ id: 3 }),
            expect.objectContaining({ id: 99 }),
        ]);
    });

    test("recovers on retry after pruning active files fails", async () => {
        store.files = [makeFile(1), makeFile(2)];
        saveCollectionFiles.mockRejectedValueOnce(new Error("storage failed"));
        fetchMock.mockImplementation(() =>
            Promise.resolve(diffResponse([trashEntry(1, 250)])),
        );
        const onSetTrashedItems = vi.fn();

        await expect(
            pullTrash([collection], onSetTrashedItems, noop),
        ).rejects.toThrow("storage failed");
        expect(store.trashTime).toBe(0);
        expect(store.files.map((f) => f.id)).toEqual([1, 2]);
        expect(onSetTrashedItems).not.toHaveBeenCalled();

        expect(await pullTrash([collection], onSetTrashedItems, noop)).toBe(
            true,
        );
        expect(fetchMock).toHaveBeenNthCalledWith(
            2,
            expect.stringContaining("sinceTime=0"),
            expect.anything(),
        );
        expect(store.files.map((f) => f.id)).toEqual([2]);
        expect(store.trashTime).toBe(250);
        expect(onSetTrashedItems).toHaveBeenCalledTimes(1);
    });

    test("notifies gallery after pruning even if cursor save fails", async () => {
        store.files = [makeFile(1), makeFile(2)];
        saveTrashLastUpdatedAt.mockRejectedValueOnce(
            new Error("cursor save failed"),
        );
        fetchMock.mockImplementation(() =>
            Promise.resolve(diffResponse([trashEntry(1, 250)])),
        );
        const onSetCollectionFiles = vi.fn();

        await expect(
            pullTrash([collection], vi.fn(), noop, onSetCollectionFiles),
        ).rejects.toThrow("cursor save failed");
        expect(store.files.map((f) => f.id)).toEqual([2]);
        expect(onSetCollectionFiles).toHaveBeenCalledWith([
            expect.objectContaining({ id: 2 }),
        ]);
        expect(store.trashTime).toBe(0);

        await pullTrash([collection], vi.fn(), noop, onSetCollectionFiles);
        expect(store.trashTime).toBe(250);
    });
});
