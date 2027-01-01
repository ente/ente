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
    savedCollectionLastSyncTime: vi.fn<() => Promise<number | undefined>>(),
    saveCollectionLastSyncTime: vi.fn(),
    savedTrashItems: vi.fn(),
    saveTrashItems: vi.fn(),
    savedTrashLastUpdatedAt: vi.fn<() => Promise<number | undefined>>(),
    saveTrashLastUpdatedAt: vi.fn(),
    savedTrashItemCollectionKeys: vi.fn(),
    saveTrashItemCollectionKeys: vi.fn(),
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

const fetchMock = vi.fn<typeof fetch>();

beforeEach(() => {
    vi.resetAllMocks();
    vi.stubGlobal("fetch", fetchMock);
    savedTrashItems.mockResolvedValue([]);
    savedTrashLastUpdatedAt.mockResolvedValue(0);
    savedTrashItemCollectionKeys.mockResolvedValue([]);
    decryptRemoteFile.mockImplementation((f: { id: number }) =>
        Promise.resolve(makeFile(f.id)),
    );
});

afterEach(() => vi.unstubAllGlobals());

describe("sync cursor monotonicity and trash self-healing", () => {
    test("pullCollectionFiles does not rewind sync cursor below latest diff updationTime", async () => {
        savedCollectionFiles.mockResolvedValue([makeFile(1)]);
        savedCollectionLastSyncTime.mockResolvedValue(100);
        fetchMock.mockResolvedValue(
            new Response(
                JSON.stringify({
                    diff: [remoteFile(1, 300, true)],
                    hasMore: false,
                }),
                { status: 200 },
            ),
        );

        await pullCollectionFiles([collection], undefined);

        expect(saveCollectionLastSyncTime).toHaveBeenCalledTimes(1);
        expect(saveCollectionLastSyncTime).toHaveBeenCalledWith(
            collection,
            300,
        );
    });

    test("pullCollectionFiles skips collections whose local sync cursor is already ahead", async () => {
        let storedFiles = [makeFile(1)];
        let storedSyncTime = 250;
        savedCollectionFiles.mockImplementation(() =>
            Promise.resolve(storedFiles),
        );
        saveCollectionFiles.mockImplementation((files: typeof storedFiles) => {
            storedFiles = files;
            return Promise.resolve();
        });
        savedCollectionLastSyncTime.mockImplementation(() =>
            Promise.resolve(storedSyncTime),
        );
        saveCollectionLastSyncTime.mockImplementation(
            (_collection: typeof collection, time: number) => {
                storedSyncTime = time;
                return Promise.resolve();
            },
        );

        const firstUpdated = await pullCollectionFiles([collection], undefined);

        expect(firstUpdated).toBe(false);
        expect(fetchMock).not.toHaveBeenCalled();
        expect(storedSyncTime).toBe(250);
        expect(storedFiles.map((f) => f.id)).toEqual([1]);

        fetchMock.mockResolvedValue(
            new Response(
                JSON.stringify({ diff: [remoteFile(2, 300)], hasMore: false }),
                { status: 200 },
            ),
        );

        const secondUpdated = await pullCollectionFiles(
            [{ ...collection, updationTime: 300 }],
            undefined,
        );

        expect(secondUpdated).toBe(true);
        expect(fetchMock).toHaveBeenCalledTimes(1);
        expect(fetchMock).toHaveBeenCalledWith(
            expect.stringContaining("sinceTime=250"),
            expect.anything(),
        );
        expect(storedFiles.map((f) => f.id)).toEqual([1, 2]);
        expect(storedSyncTime).toBe(300);
    });

    test("pullTrash prunes active files that are newly trashed or permanently deleted", async () => {
        const activeFiles = [makeFile(1), makeFile(2), makeFile(3)];
        savedCollectionFiles.mockResolvedValue(activeFiles);
        fetchMock.mockResolvedValue(
            new Response(
                JSON.stringify({
                    diff: [
                        {
                            file: remoteFile(1, 250),
                            isDeleted: false,
                            isRestored: false,
                            updatedAt: 250,
                            deleteBy: 999,
                        },
                        {
                            file: remoteFile(2, 260),
                            isDeleted: true,
                            isRestored: false,
                            updatedAt: 260,
                            deleteBy: 999,
                        },
                    ],
                    hasMore: false,
                }),
                { status: 200 },
            ),
        );
        const onSetCollectionFiles = vi.fn();

        const pruned = await pullTrash(
            [collection],
            vi.fn(),
            vi.fn(() => Promise.resolve()),
            onSetCollectionFiles,
        );

        expect(pruned).toBe(true);
        expect(saveCollectionFiles).toHaveBeenCalledWith([activeFiles[2]]);
        expect(onSetCollectionFiles).toHaveBeenCalledWith([activeFiles[2]]);
    });

    test("pullTrash recovers on retry after pruning active files fails", async () => {
        let storedFiles = [makeFile(1), makeFile(2)];
        let storedTrashItems: unknown[] = [];
        let storedTrashUpdatedAt = 0;

        savedCollectionFiles.mockImplementation(() =>
            Promise.resolve(storedFiles),
        );
        saveCollectionFiles.mockRejectedValueOnce(new Error("storage failed"));
        saveCollectionFiles.mockImplementation((files: typeof storedFiles) => {
            storedFiles = files;
            return Promise.resolve();
        });
        savedTrashItems.mockImplementation(() =>
            Promise.resolve(storedTrashItems),
        );
        saveTrashItems.mockImplementation((items: unknown[]) => {
            storedTrashItems = items;
            return Promise.resolve();
        });
        savedTrashLastUpdatedAt.mockImplementation(() =>
            Promise.resolve(storedTrashUpdatedAt),
        );
        saveTrashLastUpdatedAt.mockImplementation((time: number) => {
            storedTrashUpdatedAt = time;
            return Promise.resolve();
        });
        fetchMock.mockImplementation(() =>
            Promise.resolve(
                new Response(
                    JSON.stringify({
                        diff: [
                            {
                                file: remoteFile(1, 250),
                                isDeleted: false,
                                isRestored: false,
                                updatedAt: 250,
                                deleteBy: 999,
                            },
                        ],
                        hasMore: false,
                    }),
                    { status: 200 },
                ),
            ),
        );

        const onSetTrashedItems = vi.fn();
        await expect(
            pullTrash(
                [collection],
                onSetTrashedItems,
                vi.fn(() => Promise.resolve()),
            ),
        ).rejects.toThrow("storage failed");
        expect(storedTrashUpdatedAt).toBe(0);
        expect(storedFiles.map((f) => f.id)).toEqual([1, 2]);
        expect(onSetTrashedItems).not.toHaveBeenCalled();

        const pruned = await pullTrash(
            [collection],
            onSetTrashedItems,
            vi.fn(() => Promise.resolve()),
        );

        expect(pruned).toBe(true);
        expect(fetchMock).toHaveBeenCalledTimes(2);
        expect(fetchMock).toHaveBeenNthCalledWith(
            2,
            expect.stringContaining("sinceTime=0"),
            expect.anything(),
        );
        expect(storedFiles.map((f) => f.id)).toEqual([2]);
        expect(storedTrashUpdatedAt).toBe(250);
        expect(onSetTrashedItems).toHaveBeenCalledTimes(1);
    });

    test("pullTrash notifies gallery immediately after saving pruned files even if cursor save fails", async () => {
        let storedFiles = [makeFile(1), makeFile(2)];
        let storedTrashItems: unknown[] = [];
        let storedTrashUpdatedAt = 0;

        savedCollectionFiles.mockImplementation(() =>
            Promise.resolve(storedFiles),
        );
        saveCollectionFiles.mockImplementation((files: typeof storedFiles) => {
            storedFiles = files;
            return Promise.resolve();
        });
        savedTrashItems.mockImplementation(() =>
            Promise.resolve(storedTrashItems),
        );
        saveTrashItems.mockImplementation((items: unknown[]) => {
            storedTrashItems = items;
            return Promise.resolve();
        });
        savedTrashLastUpdatedAt.mockImplementation(() =>
            Promise.resolve(storedTrashUpdatedAt),
        );
        saveTrashLastUpdatedAt.mockRejectedValueOnce(
            new Error("cursor save failed"),
        );
        saveTrashLastUpdatedAt.mockImplementation((time: number) => {
            storedTrashUpdatedAt = time;
            return Promise.resolve();
        });
        fetchMock.mockImplementation(() =>
            Promise.resolve(
                new Response(
                    JSON.stringify({
                        diff: [
                            {
                                file: remoteFile(1, 250),
                                isDeleted: false,
                                isRestored: false,
                                updatedAt: 250,
                                deleteBy: 999,
                            },
                        ],
                        hasMore: false,
                    }),
                    { status: 200 },
                ),
            ),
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
        expect(storedFiles.map((f) => f.id)).toEqual([2]);
        expect(onSetCollectionFiles).toHaveBeenCalledWith([
            expect.objectContaining({ id: 2 }),
        ]);
        expect(storedTrashUpdatedAt).toBe(0);

        await pullTrash(
            [collection],
            vi.fn(),
            vi.fn(() => Promise.resolve()),
            onSetCollectionFiles,
        );
        expect(storedTrashUpdatedAt).toBe(250);
    });
});
