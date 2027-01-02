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

const makeFile = (id: number, collectionID = 10): EnteFile => ({
    id,
    collectionID,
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

const jsonDiffResponse = (diff: unknown[], hasMore = false) =>
    new Response(JSON.stringify({ diff, hasMore }), { status: 200 });

const fetchMock = vi.fn<typeof fetch>();
let store: {
    files: EnteFile[];
    collectionSyncTimes: Map<number, number>;
    trashItems: unknown[];
    trashUpdatedAt: number;
    trashKeys: unknown[];
};

beforeEach(() => {
    vi.resetAllMocks();
    vi.stubGlobal("fetch", fetchMock);
    store = {
        files: [],
        collectionSyncTimes: new Map(),
        trashItems: [],
        trashUpdatedAt: 0,
        trashKeys: [],
    };
    savedCollectionFiles.mockImplementation(() => Promise.resolve(store.files));
    saveCollectionFiles.mockImplementation((files) => {
        store.files = files;
        return Promise.resolve();
    });
    savedCollectionLastSyncTime.mockImplementation((col) =>
        Promise.resolve(store.collectionSyncTimes.get(col.id)),
    );
    saveCollectionLastSyncTime.mockImplementation((col, time) => {
        store.collectionSyncTimes.set(col.id, time);
        return Promise.resolve();
    });
    savedTrashItems.mockImplementation(() => Promise.resolve(store.trashItems));
    saveTrashItems.mockImplementation((items) => {
        store.trashItems = items;
        return Promise.resolve();
    });
    savedTrashLastUpdatedAt.mockImplementation(() =>
        Promise.resolve(store.trashUpdatedAt),
    );
    saveTrashLastUpdatedAt.mockImplementation((time) => {
        store.trashUpdatedAt = time;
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
    test("pullCollectionFiles does not rewind sync cursor below latest diff updationTime", async () => {
        store.files = [makeFile(1)];
        store.collectionSyncTimes.set(collection.id, 100);
        fetchMock.mockResolvedValue(
            jsonDiffResponse([remoteFile(1, 300, true)]),
        );

        const result = await pullCollectionFiles([collection], undefined);

        expect(result.didUpdateFiles).toBe(true);
        expect(result.files).toEqual([]);
        expect(store.collectionSyncTimes.get(collection.id)).toBe(300);
    });

    test("pullCollectionFiles skips collections whose local sync cursor is already ahead", async () => {
        store.files = [makeFile(1)];
        store.collectionSyncTimes.set(collection.id, 250);

        const first = await pullCollectionFiles([collection], undefined);

        expect(first.didUpdateFiles).toBe(false);
        expect(fetchMock).not.toHaveBeenCalled();
        expect(store.collectionSyncTimes.get(collection.id)).toBe(250);
        expect(store.files.map((f) => f.id)).toEqual([1]);

        fetchMock.mockResolvedValue(jsonDiffResponse([remoteFile(2, 300)]));

        const second = await pullCollectionFiles(
            [{ ...collection, updationTime: 300 }],
            undefined,
        );

        expect(second.didUpdateFiles).toBe(true);
        expect(fetchMock).toHaveBeenCalledTimes(1);
        expect(fetchMock).toHaveBeenCalledWith(
            expect.stringContaining("sinceTime=250"),
            expect.anything(),
        );
        expect(second.files.map((f) => f.id)).toEqual([1, 2]);
        expect(store.collectionSyncTimes.get(collection.id)).toBe(300);
    });

    test("pullCollectionFiles does not advance to collection metadata when pagination stalls", async () => {
        store.files = [makeFile(1)];
        store.collectionSyncTimes.set(collection.id, 100);
        fetchMock.mockResolvedValue(
            jsonDiffResponse([remoteFile(2, 100)], true),
        );

        const result = await pullCollectionFiles(
            [{ ...collection, updationTime: 500 }],
            undefined,
        );

        expect(result.didUpdateFiles).toBe(true);
        expect(store.collectionSyncTimes.get(collection.id)).toBe(100);
    });

    test("pullTrash prunes active files that are newly trashed or permanently deleted", async () => {
        store.files = [makeFile(1), makeFile(2), makeFile(3)];
        fetchMock.mockResolvedValue(
            jsonDiffResponse([trashEntry(1, 250), trashEntry(2, 260, true)]),
        );
        const onSetCollectionFiles = vi.fn();

        const pruned = await pullTrash(
            [collection],
            vi.fn(),
            vi.fn(() => Promise.resolve()),
            onSetCollectionFiles,
        );

        expect(pruned).toBe(true);
        expect(store.files.map((f) => f.id)).toEqual([3]);
        expect(onSetCollectionFiles).toHaveBeenCalledWith([
            expect.objectContaining({ id: 3 }),
        ]);
    });

    test("pullTrash reuses initialActiveFiles across pages and skips unnecessary writes", async () => {
        const activeFiles = [makeFile(1), makeFile(2)];
        store.files = activeFiles;
        fetchMock
            .mockResolvedValueOnce(
                jsonDiffResponse([trashEntry(99, 210)], true),
            )
            .mockResolvedValueOnce(
                jsonDiffResponse([trashEntry(1, 220, true)]),
            );
        const onSetCollectionFiles = vi.fn();

        const pruned = await pullTrash(
            [collection],
            vi.fn(),
            vi.fn(() => Promise.resolve()),
            onSetCollectionFiles,
            activeFiles,
        );

        expect(pruned).toBe(true);
        expect(savedCollectionFiles).not.toHaveBeenCalled();
        expect(saveCollectionFiles).toHaveBeenCalledTimes(1);
        expect(store.files.map((f) => f.id)).toEqual([2]);
        expect(onSetCollectionFiles).toHaveBeenCalledWith([
            expect.objectContaining({ id: 2 }),
        ]);
    });

    test("pullTrash recovers on retry after pruning active files fails", async () => {
        store.files = [makeFile(1), makeFile(2)];
        saveCollectionFiles.mockRejectedValueOnce(new Error("storage failed"));
        fetchMock.mockImplementation(() =>
            Promise.resolve(jsonDiffResponse([trashEntry(1, 250)])),
        );
        const onSetTrashedItems = vi.fn();

        await expect(
            pullTrash(
                [collection],
                onSetTrashedItems,
                vi.fn(() => Promise.resolve()),
            ),
        ).rejects.toThrow("storage failed");
        expect(store.trashUpdatedAt).toBe(0);
        expect(store.files.map((f) => f.id)).toEqual([1, 2]);
        expect(onSetTrashedItems).not.toHaveBeenCalled();

        const pruned = await pullTrash(
            [collection],
            onSetTrashedItems,
            vi.fn(() => Promise.resolve()),
        );

        expect(pruned).toBe(true);
        expect(fetchMock).toHaveBeenNthCalledWith(
            2,
            expect.stringContaining("sinceTime=0"),
            expect.anything(),
        );
        expect(store.files.map((f) => f.id)).toEqual([2]);
        expect(store.trashUpdatedAt).toBe(250);
        expect(onSetTrashedItems).toHaveBeenCalledTimes(1);
    });

    test("pullTrash notifies gallery immediately after saving pruned files even if cursor save fails", async () => {
        store.files = [makeFile(1), makeFile(2)];
        saveTrashLastUpdatedAt.mockRejectedValueOnce(
            new Error("cursor save failed"),
        );
        fetchMock.mockImplementation(() =>
            Promise.resolve(jsonDiffResponse([trashEntry(1, 250)])),
        );
        const onSetCollectionFiles = vi.fn();

        await expect(
            pullTrash(
                [collection],
                vi.fn(),
                vi.fn(() => Promise.resolve()),
                onSetCollectionFiles,
            ),
        ).rejects.toThrow("cursor save failed");
        expect(store.files.map((f) => f.id)).toEqual([2]);
        expect(onSetCollectionFiles).toHaveBeenCalledWith([
            expect.objectContaining({ id: 2 }),
        ]);
        expect(store.trashUpdatedAt).toBe(0);

        await pullTrash(
            [collection],
            vi.fn(),
            vi.fn(() => Promise.resolve()),
            onSetCollectionFiles,
        );
        expect(store.trashUpdatedAt).toBe(250);
    });
});
