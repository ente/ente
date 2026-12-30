import assert from "node:assert/strict";
import { test } from "vitest";
import {
    applyBookMargins,
    arrangeBookPages,
    getBookMargins,
} from "./bookLayout";
import { removePhotosFromPages } from "./bookPageEdits";
import { isBlankPage, makeBlankPage } from "./bookPages";
import { fillSpread } from "./fullSpread";
import {
    applyVariant,
    createImportedBookPages,
    getVariantPreview,
} from "./layouts";
import { placeImportedPhotos } from "./photoPlacement";
import type { Photo } from "./types";

const gallery = (count: number): Photo[] =>
    Array.from({ length: count }, (_, i) => ({
        id: String(i),
        dateTaken: i,
        fileName: `${i}.jpg`,
        width: 6000,
        height: 4000,
    }));

test("Arrange keeps removed failed originals out of every layout", () => {
    for (const failedIndex of [0, 1]) {
        const photos = gallery(5);
        photos[failedIndex]!.source = "ente";
        photos[failedIndex]!.originalStatus = "failed";
        photos[2]!.source = "ente";
        photos[2]!.originalStatus = "pending";
        photos[3]!.source = "ente";
        photos[3]!.originalStatus = "ready";
        const failedId = photos[failedIndex]!.id;
        const pages = removePhotosFromPages(
            createImportedBookPages(photos),
            new Set([failedId]),
        );
        const expected = photos
            .map((photo) => photo.id)
            .filter((id) => id !== failedId);
        for (const density of ["auto", 1, 2, 3, 4] as const) {
            const result = arrangeBookPages(pages, photos, density);
            assert.deepEqual(
                result.pages.flatMap((page) =>
                    page.slots.map((slot) => slot.photoId),
                ),
                expected,
            );
            assert.equal(result.unused, 0);
        }
    }
});

test("four per page fits all 350 photos in a 90-page book including covers", () => {
    const photos = gallery(350);
    const original = createImportedBookPages(photos);
    assert.equal(original.length, 100);
    const { pages, unused } = arrangeBookPages(original, photos, 4);
    assert.equal(pages.length, 90);
    assert.equal(unused, 0);
    assert.equal(pages[0], original[0]);
    assert.equal(pages.at(-1), original.at(-1));
    assert.ok(pages.slice(1, -2).every((p) => p.slots.length === 4));
    assert.equal(pages.at(-2)!.slots.length, 1);
    assert.deepEqual(
        pages.flatMap((p) => p.slots.map((slot) => slot.photoId)),
        photos.map((photo) => photo.id),
    );
    assert.equal(arrangeBookPages(pages, photos, 4).pages, pages);
});

test("all densities shrink a longer book to the same size as a fresh layout", () => {
    for (const count of [1, 8, 23, 24, 90, 93, 98, 99, 100, 104, 220, 410]) {
        const photos = gallery(count);
        const short = createImportedBookPages(photos.slice(0, 1));
        const long = [
            ...short.slice(0, -1),
            ...Array.from({ length: 100 - short.length }, makeBlankPage),
            short.at(-1)!,
        ];
        for (const density of ["auto", 1, 2, 3, 4] as const) {
            const fresh = arrangeBookPages(short, photos, density);
            const { pages, unused } = arrangeBookPages(long, photos, density);
            const photoIds = (page: (typeof pages)[number]) =>
                page.slots.map((s) => s.photoId);
            assert.deepEqual(pages.map(photoIds), fresh.pages.map(photoIds));
            assert.equal(unused, fresh.unused);
            assert.equal(arrangeBookPages(pages, photos, density).pages, pages);
        }
    }
});

test("shrinking keeps late spreads facing, preserves authored text, and reuses required blanks", () => {
    const photos = gallery(98);
    let original = Array.from({ length: 100 }, makeBlankPage);
    original[0]!.slots = applyVariant("1-full", ["0"]);
    for (const [index, photoId] of [
        [72, "96"],
        [90, "97"],
    ] as const) {
        original[index]!.slots = applyVariant("1-full", [photoId]);
        original = fillSpread(original, original[index]!.id);
    }
    original[85]!.centerText = "Chapter";
    original[95]!.slots = applyVariant("1-full", ["4"]);
    original[95]!.bottomCaption = "The end";
    const { pages, unused } = arrangeBookPages(original, photos, 4);
    assert.equal(unused, 0);
    assert.equal(pages.length, 34);
    const first = pages.indexOf(original[72]!);
    const second = pages.indexOf(original[90]!);
    assert.equal(first, 26);
    assert.equal(second, 30);
    assert.equal(pages[first + 1], original[73]);
    assert.equal(pages[second + 1], original[91]);
    assert.ok(isBlankPage(pages[first - 1]!));
    assert.equal(pages[first + 2], original[85]);
    assert.equal(pages.at(-2)!.id, original[95]!.id);
    assert.equal(pages.at(-2)!.bottomCaption, "The end");
    assert.equal(original[95]!.slots[0]!.photoId, "4");
    assert.equal(arrangeBookPages(pages, photos, 4).pages, pages);
});

test("numbered layouts use all available pages before sampling from the full gallery", () => {
    for (const size of [1, 2, 3, 4] as const) {
        const capacity = 98 * size;
        for (const count of [
            0,
            1,
            size + 1,
            22 * size,
            22 * size + 1,
            23 * size,
            capacity - 1,
            capacity,
            capacity + 1,
            600,
        ]) {
            const photos = gallery(count + 1);
            const initial = createImportedBookPages(photos.slice(0, 1));
            const { pages, unused } = arrangeBookPages(
                initial,
                photos.toReversed(),
                size,
            );
            const used = Math.min(count, capacity);
            const photoPages = Math.ceil(used / size);
            assert.equal(
                pages.length,
                Math.max(24, 2 + photoPages + (photoPages % 2)),
            );
            assert.equal(unused, count - used);
            assert.equal(pages[0], initial[0]);
            assert.equal(pages.at(-1), initial.at(-1));
            for (let i = 0; i < pages.length - 2; i++)
                assert.equal(
                    pages[i + 1]!.slots.length,
                    Math.min(size, Math.max(0, used - i * size)),
                );
            const ids = pages
                .slice(1, -1)
                .flatMap((p) => p.slots.map((s) => Number(s.photoId)));
            if (used) {
                assert.equal(ids[0], 1);
                assert.equal(ids.at(-1), count);
            }
            if (used > 1) {
                const gaps = ids.slice(1).map((v, i) => v - ids[i]!);
                assert.ok(Math.min(...gaps) >= 1);
                assert.ok(Math.max(...gaps) - Math.min(...gaps) <= 1);
            }
            assert.equal(arrangeBookPages(pages, photos, size).pages, pages);
        }
    }
});

test("Auto uses import grouping and respects an odd number of available photo pages", () => {
    const photos = gallery(1000);
    for (const count of [1, 8, 43, 77, 223, 1000]) {
        const book = createImportedBookPages(photos.slice(0, count));
        assert.equal(
            arrangeBookPages(book, photos.slice(0, count), "auto").pages,
            book,
        );
    }
    const original = createImportedBookPages(photos.slice(0, 3));
    original[3]!.centerText = "Chapter two";
    const auto = arrangeBookPages(original, photos, "auto");
    assert.equal(auto.pages.length, 100);
    assert.equal(auto.pages[3], original[3]);
    assert.equal(auto.pages.at(-2)!.slots.at(-1)!.photoId, "999");
    assert.ok(auto.unused > 0);
    const dense = arrangeBookPages(auto.pages, photos, 4);
    assert.equal(dense.unused, photos.length - (1 + 97 * 4));
});

test("zero or one available spot and an existing longer book retain protected content", () => {
    const photos = gallery(3);
    const pages = Array.from({ length: 100 }, () => ({
        ...makeBlankPage(),
        centerText: "A chapter",
    }));
    pages[0]!.slots = applyVariant("1-full", ["0"]);
    for (const density of ["auto", 1] as const) {
        const full = arrangeBookPages(pages, photos, density);
        assert.equal(full.pages, pages);
        assert.equal(full.unused, 2);
    }
    pages[3]!.centerText = "";
    const one = arrangeBookPages(pages, photos, 1);
    assert.equal(one.pages.length, 100);
    assert.equal(one.pages[3]!.slots[0]!.photoId, "1");
    assert.equal(one.unused, 1);
});

test("Auto reserves room for a caption left behind when its photo moves", () => {
    const photos = gallery(30);
    const original = Array.from({ length: 100 }, makeBlankPage);
    original[0]!.slots = applyVariant("1-full", ["0"]);
    original[80]!.slots = applyVariant("1-moderate", ["29"]);
    original[80]!.bottomCaption = "Last day";
    const { pages } = arrangeBookPages(original, photos, "auto");
    assert.equal(pages.length, 24);
    assert.equal(pages.at(-2)!.id, original[80]!.id);
    assert.equal(pages.at(-2)!.bottomCaption, "Last day");
    assert.equal(arrangeBookPages(pages, photos, "auto").pages, pages);
});

test("rearranging retains crops, captions and protected spreads, including when new pages are added", () => {
    const photos = gallery(150);
    const initial = createImportedBookPages(photos.slice(0, 3));
    initial[4]!.bottomCaption = "Text only";
    const pages = fillSpread(initial, initial[2]!.id);
    const first = pages[1]!;
    first.topCaption = "First day";
    Object.assign(first.slots[0]!, {
        cropX: 0.23,
        cropZoom: 1.8,
        rotation: 90,
    });
    const narrow = applyBookMargins(pages, "narrow");
    const original = structuredClone(narrow);
    for (const density of ["auto", 1, 2, 3, 4] as const) {
        const result = arrangeBookPages(narrow, photos, density, "narrow");
        const p = result.pages[1]!;
        assert.equal(p.topCaption, first.topCaption);
        assert.equal(p.slots[0]!.id, first.slots[0]!.id);
        assert.equal(p.slots[0]!.cropX, 0.23);
        assert.equal(p.slots[0]!.cropZoom, 1.8);
        assert.equal(p.slots[0]!.rotation, 90);
        for (const i of [0, 2, 3, 4]) assert.equal(result.pages[i], narrow[i]);
        assert.equal(result.pages.at(-1), narrow.at(-1));
        assert.equal(getBookMargins(result.pages).checked, "narrow");
        const ids = result.pages.flatMap((p) => p.slots.map((s) => s.photoId));
        assert.equal(ids.filter((id) => id === "2").length, 2);
        assert.equal(photos.length - new Set(ids).size, result.unused);
    }
    assert.deepEqual(narrow, original);
});

test("bulk margins preserve mirrored grids and resize older pages without a variant", () => {
    const pages = Array.from({ length: 24 }, makeBlankPage);
    const page = pages[1]!;
    page.layoutVariant = "2-big-right";
    page.slots = applyVariant(page.layoutVariant, ["a", "b"]);
    page.bottomCaption = "Saved";
    pages[2]!.slots = applyVariant("2-side", ["c", "d"]).slice(1);
    const edged = applyBookMargins(pages, "edge-to-edge");
    assert.equal(edged[0], pages[0]);
    assert.equal(edged[3]!.margin, "edge-to-edge");
    assert.equal(edged[3]!.slots, pages[3]!.slots);
    assert.equal(edged.at(-1), pages.at(-1));
    assert.deepEqual(edged[1]!.slots[0], {
        ...page.slots[0],
        ...getVariantPreview("2-big-right", "edge-to-edge")[0],
    });
    assert.equal(edged[1]!.bottomCaption, "Saved");
    assert.ok(edged[2]!.slots[0]!.x > 49);
    const restored = applyBookMargins(edged, "standard");
    assert.ok(
        Math.abs(restored[2]!.slots[0]!.width - pages[2]!.slots[0]!.width) <
            1e-8,
    );
});

test("only single interior photo pages determine the checked margin and the margin of new pages", () => {
    const photos = gallery(30);
    const initial = createImportedBookPages(photos.slice(0, 3));
    const spread = fillSpread(initial, initial[2]!.id);
    const pages = applyBookMargins(spread, "edge-to-edge");
    pages[5] = { ...pages[5]!, margin: "narrow", centerText: "A chapter" };
    assert.deepEqual(getBookMargins(pages, "standard"), {
        checked: "edge-to-edge",
        inherited: "edge-to-edge",
    });
    const imported = placeImportedPhotos(pages, photos, photos.slice(3, 5), {
        kind: "end",
    });
    assert.equal(imported[pages.length - 1]!.margin, "edge-to-edge");
    const arranged = arrangeBookPages(pages, photos, 1, "standard").pages;
    const newPhotoPages = arranged
        .slice(pages.length - 1, -1)
        .filter((p) => p.slots.length);
    assert.ok(newPhotoPages.length > 0);
    assert.ok(newPhotoPages.every((p) => p.margin === "edge-to-edge"));
    assert.deepEqual(arranged.slice(2, 4), spread.slice(2, 4));

    pages[4] = {
        ...makeBlankPage(),
        layoutVariant: "1-moderate",
        slots: applyVariant("1-moderate", [photos[3]!.id]),
    };
    const mixed = getBookMargins(pages, "narrow");
    assert.deepEqual(mixed, { checked: undefined, inherited: "narrow" });
    const appended = placeImportedPhotos(
        pages,
        photos,
        photos.slice(4, 5),
        { kind: "end" },
        undefined,
        "narrow",
    );
    assert.equal(appended[pages.length - 1]!.margin, "narrow");
    const updated = applyBookMargins(pages, mixed.inherited, "empty");
    assert.equal(updated[1], pages[1]);
    assert.equal(updated[4], pages[4]);
    const blanks = Array.from({ length: 4 }, makeBlankPage);
    assert.deepEqual(getBookMargins(blanks, "narrow"), {
        checked: "narrow",
        inherited: "narrow",
    });
});
