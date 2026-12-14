import type { Collection } from "ente-media/collection";
import { expect, test } from "vitest";
import { reconcileSharingCollection } from "../src/components/collections/sharing-collection";

const album = (email: string, role = "VIEWER"): Collection => ({
    id: 42,
    type: "album",
    name: "Album",
    key: "key",
    owner: { id: 1 },
    sharees: [{ id: 2, email, role }],
    publicURLs: [],
    updationTime: 1,
});

test("keeps refreshed participant details when gallery participants are unchanged", () => {
    const old = album("old@example.com");
    const fresh = album("new@example.com");
    expect(
        reconcileSharingCollection(old, album("old@example.com"), fresh)
            .sharees,
    ).toEqual(fresh.sharees);
});

test("accepts a changed participant list from the gallery", () => {
    const changed = album("new@example.com", "COLLABORATOR");
    expect(
        reconcileSharingCollection(
            album("old@example.com"),
            changed,
            album("new@example.com"),
        ).sharees,
    ).toEqual(changed.sharees);
});

test("accepts public-link removal while preserving refreshed participants", () => {
    const previous = { ...album("old@example.com"), publicURLs: [{} as never] };
    const incoming = album("old@example.com");
    const result = reconcileSharingCollection(
        previous,
        incoming,
        album("new@example.com"),
    );
    expect(result).toMatchObject({
        publicURLs: [],
        sharees: [{ email: "new@example.com" }],
    });
});
