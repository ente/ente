import assert from "node:assert/strict";
import { test } from "vitest";
import { makeBlankPage, normalizeBookPages } from "./bookPages";
import {
    alignFullSpreads,
    canFillSpread,
    fillSpread,
    fullSpreadRange,
    needsSpreadBlank,
    splitFullSpread,
    updatePhotoSlot,
} from "./fullSpread";
import { getPhotoDrawLayout } from "./photoCrop";
import {
    availablePhotoSpaces,
    placeGalleryPhoto,
    placeImportedPhotos,
} from "./photoPlacement";
import type { BookPage, PhotoSlot } from "./types";

const photoSlot = (): PhotoSlot => ({
    id: crypto.randomUUID(),
    photoId: "photo",
    x: 10,
    y: 10,
    width: 80,
    height: 80,
    cropX: 0.5,
    cropY: 0.5,
    cropZoom: 1,
});

function book(source = 2): BookPage[] {
    const pages = Array.from({ length: 24 }, makeBlankPage);
    pages[source]!.slots = [photoSlot()];
    return pages;
}

test("full-spread layouts require one photo and a real empty facing page", () => {
    for (const index of [0, 1, 22, 23]) {
        const pages = book(index);
        assert.equal(canFillSpread(pages, pages[index]!.id), false);
    }
    for (const index of [2, 3]) {
        const pages = book(index);
        const sourceId = pages[index]!.id;
        const facing = pages[index === 2 ? 3 : 2]!;
        assert.equal(canFillSpread(pages, sourceId), true);
        facing.slots = [photoSlot()];
        assert.equal(canFillSpread(pages, sourceId), false);
        facing.slots = [];
        for (const field of [
            "topCaption",
            "bottomCaption",
            "centerText",
        ] as const) {
            facing[field] = "Keep this text";
            assert.equal(canFillSpread(pages, sourceId), false);
            facing[field] = "";
        }
        pages[index]!.slots.push(photoSlot());
        assert.equal(canFillSpread(pages, sourceId), false);
    }
});

test("filling and splitting either side preserves page order and the original photo side", () => {
    for (const index of [2, 3]) {
        const pages = book(index);
        pages[index]!.topCaption = "A memory";
        const sourceId = pages[index]!.id;
        const filled = fillSpread(pages, sourceId);
        assert.deepEqual(
            filled.map((page) => page.id),
            pages.map((page) => page.id),
        );
        assert.equal(filled[2]!.slots[0]!.spread?.side, "left");
        assert.equal(filled[3]!.slots[0]!.spread?.side, "right");
        assert.deepEqual(fullSpreadRange(filled, 2), { start: 2, end: 3 });
        assert.deepEqual(fullSpreadRange(filled, 3), { start: 2, end: 3 });
        const split = splitFullSpread(filled, filled[index === 2 ? 3 : 2]!.id);
        assert.equal(split[index]!.slots[0]!.photoId, "photo");
        assert.equal(split[index]!.slots[0]!.spread, undefined);
        assert.equal(split[index === 2 ? 3 : 2]!.slots.length, 0);
        assert.equal(split[index]!.topCaption, "A memory");
    }
});

test("panning, zooming, rotating and replacing either half update the same photo", () => {
    const pages = book();
    const filled = fillSpread(pages, pages[2]!.id);
    const changed = updatePhotoSlot(
        filled,
        filled[3]!.id,
        filled[3]!.slots[0]!.id,
        { cropX: 0.2, cropY: 0.8, cropZoom: 1.4, rotation: 90 },
    );
    for (const index of [2, 3]) {
        assert.equal(changed[index]!.slots[0]!.cropX, 0.2);
        assert.equal(changed[index]!.slots[0]!.cropY, 0.8);
        assert.equal(changed[index]!.slots[0]!.cropZoom, 1.4);
        assert.equal(changed[index]!.slots[0]!.rotation, 90);
        assert.equal(availablePhotoSpaces(changed[index]!), 0);
    }
    const replaced = placeGalleryPhoto(
        changed,
        [
            {
                id: "replacement",
                fileName: "new.jpg",
                width: 1200,
                height: 800,
                dateTaken: 0,
            },
        ],
        "replacement",
        changed[3]!.id,
        changed[3]!.slots[0]!.id,
    );
    assert.equal(replaced[2]!.slots[0]!.photoId, "replacement");
    assert.equal(replaced[3]!.slots[0]!.photoId, "replacement");
    assert.equal(replaced[2]!.slots[0]!.spread?.side, "left");
    assert.equal(replaced[3]!.slots[0]!.spread?.side, "right");
});

test("editing reused photos keeps ordinary pages and other full spreads independent", () => {
    let pages = book();
    pages[4]!.slots = [photoSlot(), photoSlot()];
    pages[6]!.slots = [photoSlot()];
    pages = fillSpread(pages, pages[2]!.id);
    pages = fillSpread(pages, pages[6]!.id);
    const original = structuredClone(pages);

    const ordinaryEdit = updatePhotoSlot(
        pages,
        pages[4]!.id,
        pages[4]!.slots[0]!.id,
        { rotation: 90, cropZoom: 1.4 },
    );
    for (const index of [2, 3, 6, 7])
        assert.deepEqual(ordinaryEdit[index], original[index]);
    assert.deepEqual(ordinaryEdit[4]!.slots[1], original[4]!.slots[1]);

    const spreadEdit = updatePhotoSlot(
        ordinaryEdit,
        ordinaryEdit[3]!.id,
        ordinaryEdit[3]!.slots[0]!.id,
        { cropX: 0.2, cropZoom: 2 },
    );
    assert.equal(spreadEdit[2]!.slots[0]!.cropX, 0.2);
    assert.equal(spreadEdit[3]!.slots[0]!.cropZoom, 2);
    assert.deepEqual(spreadEdit[4], ordinaryEdit[4]);
    for (const index of [6, 7])
        assert.deepEqual(spreadEdit[index], original[index]);
    assert.deepEqual(pages, original);
});

test("both rendered halves share a continuous crop at every rotation and zoom", () => {
    const pages = book();
    const filled = fillSpread(pages, pages[2]!.id);
    for (const rotation of [0, 90, 180, 270]) {
        for (const cropZoom of [1, 1.2, 3]) {
            for (const cropX of [0, 0.5, 1]) {
                const left = getPhotoDrawLayout(
                    { ...filled[2]!.slots[0]!, rotation, cropZoom, cropX },
                    1200,
                    800,
                    1000,
                    1000,
                );
                const right = getPhotoDrawLayout(
                    { ...filled[3]!.slots[0]!, rotation, cropZoom, cropX },
                    1200,
                    800,
                    1000,
                    1000,
                );
                assert.deepEqual(left, { ...right, x: right.x + 1000 });
                assert.ok(Math.abs(left.width / left.height - 1.5) < 1e-8);
                const width = rotation % 180 ? left.height : left.width;
                assert.ok(left.x - width / 2 <= 1e-8);
                assert.ok(left.x + width / 2 >= 2000 - 1e-8);
            }
        }
    }
});

test("only odd insertions before a full spread need an extra page", () => {
    const pages = book(8);
    const filled = fillSpread(pages, pages[8]!.id);
    for (const index of [1, 2, 8]) {
        assert.equal(needsSpreadBlank(filled, index, 1), true);
        assert.equal(needsSpreadBlank(filled, index, 3), true);
        assert.equal(needsSpreadBlank(filled, index, 2), false);
    }
    assert.equal(needsSpreadBlank(filled, 10, 1), false);
    assert.equal(needsSpreadBlank(pages, 2, 1), false);
});

test("alignment preserves photo pairs after a preceding page is removed or moved", () => {
    const pages = book(8);
    const filled = fillSpread(pages, pages[8]!.id);
    const removed = filled.filter((_, index) => index !== 2);
    const aligned = normalizeBookPages(alignFullSpreads(removed));
    assert.equal(aligned.length, 24);
    assert.equal(aligned[8]!.id, filled[8]!.id);
    assert.equal(aligned[9]!.id, filled[9]!.id);
    assert.equal(aligned[7]!.slots.length, 0);
    assert.equal(alignFullSpreads(filled), filled);
});

test("import overflow preserves full spreads and never inserts between their halves", () => {
    const pages = book(8);
    const filled = fillSpread(pages, pages[8]!.id);
    const photos = Array.from({ length: 5 }, (_, i) => ({
        id: `added-${i}`,
        fileName: `${i}.jpg`,
        width: 1200,
        height: 800,
        dateTaken: i,
    }));
    const before = placeImportedPhotos(filled, photos, photos, {
        kind: "page",
        pageId: filled[2]!.id,
    });
    assert.equal(before.length, 26);
    assert.equal(before[2]!.slots.length, 4);
    assert.equal(before[3]!.slots.length, 1);
    assert.equal(before[4]!.slots.length, 0);
    assert.equal(before[10]!.id, filled[8]!.id);
    assert.equal(before[11]!.id, filled[9]!.id);
    for (const index of [8, 9]) {
        const after = placeImportedPhotos(filled, photos, photos, {
            kind: "page",
            pageId: filled[index]!.id,
        });
        assert.equal(after[8]!.id, filled[8]!.id);
        assert.equal(after[9]!.id, filled[9]!.id);
        assert.equal(after[10]!.slots.length, 4);
        assert.equal(after[11]!.slots.length, 1);
    }
});
