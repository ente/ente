import type { LocalUser } from "ente-accounts/services/user";
import { generateKey } from "ente-base/crypto";
import { apiURL } from "ente-base/origins";
import {
    bindCollectionSession,
    pullCollections,
    respondToCollectionShareRequest,
    unbindCollectionSession,
} from "ente-new/photos/services/collection";
import {
    saveCollections,
    saveCollectionsUpdationTime,
} from "ente-new/photos/services/photos-fdb";
import {
    decryptPendingShare,
    openCollectionKey,
    type Session,
} from "ente-photos-wasm";
import { afterEach, beforeEach, expect, test, vi } from "vitest";
import {
    galleryReducer,
    initialGalleryState,
} from "../src/components/gallery/reducer";

vi.mock("i18next", () => ({
    t: (key: string, options?: { name: string }) =>
        key == "person_favorites" ? `${options?.name}'s favorites` : key,
}));
vi.mock("ente-base/crypto", () => import("ente-base/crypto/libsodium"));
vi.mock("ente-base/http", () => ({
    authenticatedRequestHeaders: () => Promise.resolve({}),
    ensureOk: vi.fn(),
}));
vi.mock("ente-base/origins", () => ({
    apiURL: vi.fn((path: string) => Promise.resolve(path)),
}));
vi.mock("ente-photos-wasm", () => ({
    decryptPendingShare: vi.fn(),
    openCollectionKey: vi.fn(),
    respondToCollectionShareRequest: vi.fn(),
}));
vi.mock("ente-new/photos/services/photos-fdb", () => ({
    savedCollections: () => Promise.resolve([]),
    savedCollectionsUpdationTime: () => Promise.resolve(50),
    removeCollectionIDLastSyncTime: vi.fn(),
    saveCollections: vi.fn(),
    saveCollectionsUpdationTime: vi.fn(),
}));

const invitedBy = { id: 3, email: "admin@example.org" };
const album = {
    id: 10,
    name: "Maple",
    owner: { id: 2, email: "owner@example.org" },
    type: "album",
    encryptedKey: "sealed",
    updationTime: 60,
};
const invitation = {
    collectionID: album.id,
    albumName: album.name,
    isFavorites: false,
    ownerEmail: album.owner.email,
    inviterID: invitedBy.id,
    inviterEmail: invitedBy.email,
};
const pending = {
    collectionID: album.id,
    albumName: album.name,
    isFavorites: false,
    ownerEmail: album.owner.email,
    invitedBy,
};
const fetchMock = vi.fn<typeof fetch>();

beforeEach(async () => {
    vi.mocked(openCollectionKey).mockResolvedValue(await generateKey());
    vi.mocked(decryptPendingShare).mockResolvedValue(invitation);
    bindCollectionSession({ acceptsPq: true } as Session);
    vi.stubGlobal("fetch", fetchMock);
});

afterEach(() => {
    unbindCollectionSession();
    vi.unstubAllGlobals();
    vi.clearAllMocks();
});

test("an empty collection diff can include separate invitations from one sender", async () => {
    vi.mocked(decryptPendingShare)
        .mockResolvedValueOnce(invitation)
        .mockResolvedValueOnce({
            ...invitation,
            collectionID: 11,
            albumName: "Cedar",
        });
    fetchMock.mockResolvedValueOnce(
        Response.json({
            collections: [],
            pendingShares: [
                { ...album, invitedBy },
                { ...album, id: 11, invitedBy },
            ],
        }),
    );

    expect(await pullCollections(true)).toEqual({
        collections: [],
        pendingShares: [
            pending,
            { ...pending, collectionID: 11, albumName: "Cedar" },
        ],
    });
    expect(apiURL).toHaveBeenCalledExactlyOnceWith("/collections/v2", {
        sinceTime: 50,
        pq: true,
        includePendingShares: true,
    });
    expect(fetchMock).toHaveBeenCalledOnce();
    expect(saveCollections).not.toHaveBeenCalled();
    expect(saveCollectionsUpdationTime).not.toHaveBeenCalled();
});

test("shared Favorites use the owner's initial, not the inviting admin's", async () => {
    const favorites = {
        ...invitation,
        isFavorites: true,
        albumName: "Favorites",
    };
    vi.mocked(decryptPendingShare)
        .mockResolvedValueOnce(favorites)
        .mockResolvedValueOnce({
            ...favorites,
            collectionID: 11,
            ownerEmail: undefined,
        });
    fetchMock.mockResolvedValueOnce(
        Response.json({
            collections: [],
            pendingShares: [{ id: 10 }, { id: 11 }],
        }),
    );

    const state = galleryReducer(
        { ...initialGalleryState, user: { id: 1 } as LocalUser },
        { type: "setCollections", ...(await pullCollections(true)) },
    );
    expect(state.pendingShares.map((share) => share.albumName)).toEqual([
        "O's favorites",
        "shared_favorites",
    ]);
});

test("a bad invitation does not block regular album sync", async () => {
    vi.mocked(decryptPendingShare).mockRejectedValueOnce(
        new Error("Invalid invitation"),
    );
    fetchMock.mockResolvedValueOnce(
        Response.json({ collections: [album], pendingShares: [{ id: 11 }] }),
    );
    const { collections, pendingShares } = await pullCollections(true);
    expect(pendingShares).toEqual([]);
    expect(collections.map((c) => c.id)).toEqual([10]);
    expect(saveCollections).toHaveBeenCalledWith(collections);
    expect(saveCollectionsUpdationTime).toHaveBeenCalledWith(60);
});

test("without opt-in no pending shares are requested or opened", async () => {
    fetchMock.mockResolvedValueOnce(
        Response.json({
            collections: [],
            pendingShares: [{ ...album, invitedBy }],
        }),
    );
    expect((await pullCollections(false)).pendingShares).toEqual([]);
    expect(apiURL).toHaveBeenCalledExactlyOnceWith("/collections/v2", {
        sinceTime: 50,
        pq: true,
    });
    expect(openCollectionKey).not.toHaveBeenCalled();
    expect(decryptPendingShare).not.toHaveBeenCalled();
});

test("a removal keeps its invitation while an accepted album drops it", async () => {
    vi.mocked(decryptPendingShare)
        .mockResolvedValueOnce(invitation)
        .mockResolvedValueOnce({ ...invitation, collectionID: 11 });
    fetchMock.mockResolvedValueOnce(
        Response.json({
            collections: [
                album,
                {
                    id: 11,
                    owner: { id: 2 },
                    type: "album",
                    encryptedKey: "",
                    updationTime: 62,
                    isDeleted: true,
                },
            ],
            pendingShares: [
                { ...album, invitedBy },
                { ...album, id: 11, invitedBy },
            ],
        }),
    );
    const state = galleryReducer(
        { ...initialGalleryState, user: { id: 1 } as LocalUser },
        { type: "setCollections", ...(await pullCollections(true)) },
    );
    expect(state.pendingShares.map((share) => share.collectionID)).toEqual([
        11,
    ]);
    expect([...state.collectionNameByID.keys()]).toEqual([10]);
});

test("answering a stale invitation keeps the new inviter's request", () => {
    const replacement = { ...pending, invitedBy: album.owner };
    const state = galleryReducer(
        { ...initialGalleryState, pendingShares: [replacement] },
        {
            type: "removePendingShare",
            collectionID: album.id,
            inviterID: invitedBy.id,
        },
    );
    expect(state.pendingShares).toEqual([replacement]);
});

test("an older pull cannot restore an answered invitation", async () => {
    const maple = pending;
    const cedar = { ...pending, collectionID: 11, albumName: "Cedar" };
    const response = Promise.withResolvers<Response>();
    fetchMock.mockReturnValueOnce(response.promise);
    const pull = pullCollections(true);
    await vi.waitFor(() => expect(fetchMock).toHaveBeenCalledOnce());

    await respondToCollectionShareRequest(maple, "decline");
    const state = galleryReducer(
        {
            ...initialGalleryState,
            user: { id: 1 } as LocalUser,
            pendingShares: [maple, cedar],
        },
        {
            type: "removePendingShare",
            collectionID: maple.collectionID,
            inviterID: maple.invitedBy.id,
        },
    );
    expect(state.pendingShares).toEqual([cedar]);

    response.resolve(
        Response.json({
            collections: [{ ...album, id: 12 }],
            pendingShares: [{ ...album, invitedBy }],
        }),
    );
    const updated = galleryReducer(state, {
        type: "setCollections",
        ...(await pull),
    });
    expect(updated.pendingShares).toEqual([cedar]);
    expect(updated.collectionNameByID.has(12)).toBe(true);
});
