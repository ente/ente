import assert from "node:assert/strict";
import { test } from "vitest";
import {
    deleteBookPage,
    insertBookPages,
    pageDeleteRange,
    removePhotosFromPages,
    reorderBookPages,
    setBookPageLayout,
} from "./bookPageEdits";
import { isBlankPage, makeBlankPage } from "./bookPages";
import { fillSpread } from "./fullSpread";
import { applyVariant } from "./layouts";
import { placeImportedPhotos } from "./photoPlacement";
import type { BookPage, Photo } from "./types";

function makeBook(count = 30, spreadStarts = [4, 10, 16]) {
    let pages = Array.from({ length: count }, (_, index) => ({
        ...makeBlankPage(),
        id: `page-${index}`,
        slots:
            index < count - 1 ? applyVariant("1-full", [`photo-${index}`]) : [],
    }));
    for (const index of spreadStarts) {
        pages[index + 1]!.slots = [];
        pages = fillSpread(pages, pages[index]!.id);
    }
    return pages;
}

function assertSpreads(pages: BookPage[]) {
    assert.equal(pages.length % 2, 0);
    assert.ok(pages.length >= 24 && pages.length <= 100);
    for (const [index, page] of pages.entries()) {
        const slot = page.slots[0];
        if (!slot?.spread) continue;
        const isLeft = slot.spread.side === "left";
        assert.equal(index % 2, isLeft ? 0 : 1);
        assert.ok(index >= 2 && index < pages.length - 1);
        const facing = pages[index + (isLeft ? 1 : -1)]!.slots[0]!;
        assert.equal(facing.spread?.sourcePageId, slot.spread.sourcePageId);
        assert.notEqual(facing.spread.side, slot.spread.side);
        assert.equal(facing.photoId, slot.photoId);
        assert.equal(facing.cropX, slot.cropX);
        assert.equal(facing.cropY, slot.cropY);
        assert.equal(facing.cropZoom, slot.cropZoom);
        assert.equal(facing.rotation, slot.rotation);
    }
}

test("cycling grid margins preserves crops, captions and the chosen layout", () => {
    const pages = makeBook();
    const page = pages[1]!;
    page.layoutVariant = "2-big-right";
    page.bottomCaption = "Our trip";
    page.slots = applyVariant(page.layoutVariant, ["a", "b"]);
    Object.assign(page.slots[0]!, { cropX: 0.3, cropZoom: 1.5, rotation: 90 });
    const narrow = setBookPageLayout(
        pages,
        page.id,
        page.layoutVariant,
        "narrow",
    );
    const edge = setBookPageLayout(
        narrow,
        page.id,
        page.layoutVariant,
        "edge-to-edge",
    );
    const restored = setBookPageLayout(
        edge,
        page.id,
        page.layoutVariant,
        "standard",
    );
    assert.deepEqual(restored[1], { ...page, margin: "standard" });
    const switched = setBookPageLayout(narrow, page.id, "2-stacked")[1]!;
    assert.equal(switched.margin, "narrow");
    assert.equal(switched.slots[0]!.y, narrow[1]!.slots[0]!.y);
    assert.equal(switched.bottomCaption, page.bottomCaption);
});

test("removing photos clears every placement and preserves other photos and captions", () => {
    const pages = makeBook();
    pages[1]!.slots.push({ ...pages[4]!.slots[0]!, spread: undefined });
    pages[1]!.bottomCaption = "Our trip";
    const before = structuredClone(pages);
    const result = removePhotosFromPages(
        pages,
        new Set(["photo-0", "photo-4"]),
    );
    assert.equal(result.length, pages.length);
    assert.equal(result[0]!.slots.length, 0);
    assert.deepEqual(result[1]!.slots, [before[1]!.slots[0]]);
    assert.equal(result[1]!.bottomCaption, "Our trip");
    assert.equal(result[4]!.slots.length, 0);
    assert.equal(result[5]!.slots.length, 0);
    assertSpreads(result);
    assert.deepEqual(pages, before);
});

test("deleting either facing blank removes the pair and moves the next spread forward", () => {
    const pages = makeBook(26, [8]);
    pages[6] = makeBlankPage();
    pages[7] = makeBlankPage();
    const expected = [...pages.slice(0, 6), ...pages.slice(8)];
    for (const index of [6, 7]) {
        const result = deleteBookPage(pages, pages[index]!.id);
        assert.deepEqual(result.pages, expected);
        assert.equal(result.spreadPaddingCount, 0);
        assertSpreads(result.pages);
    }
    for (const length of [24, 25]) {
        const short = pages.slice(0, length - 1).concat(pages.at(-1)!);
        assert.equal(deleteBookPage(short, short[7]!.id).pages, short);
    }
});

test("a blank page only pairs with a blank on the facing interior page", () => {
    const pages = Array.from({ length: 26 }, makeBlankPage);
    for (const index of [0, 1, 24, 25])
        assert.deepEqual(pageDeleteRange(pages, index), {
            start: index,
            end: index,
        });
    pages[7]!.topCaption = "Day one";
    for (const index of [6, 7])
        assert.deepEqual(pageDeleteRange(pages, index), {
            start: index,
            end: index,
        });
    const { pages: remaining } = deleteBookPage(pages, pages[6]!.id);
    assert.ok(remaining.includes(pages[7]!));
});

test("deleting a blank after writing on the inserted page reports its replacement", () => {
    const original = makeBook();
    const first = makeBlankPage();
    const inserted = insertBookPages(original, first, 0);
    assert.equal(inserted.spreadPaddingCount, 1);
    const pages = inserted.pages.map((page) =>
        page.id === first.id ? { ...page, centerText: "Our trip" } : page,
    );
    pages[25] = { ...makeBlankPage(), id: pages[25]!.id };
    const spareId = pages[25].id;
    const before = structuredClone(pages);
    const deleted = deleteBookPage(pages, pages[2]!.id);
    assert.equal(deleted.spreadPaddingCount, 1);
    assert.equal(deleted.pages.length, pages.length);
    assert.equal(deleted.pages[1]!.centerText, "Our trip");
    assert.ok(deleted.pages.some((page) => page.id === spareId));
    const spreadIndex = deleted.pages.findIndex((page) => page.id === "page-4");
    assert.ok(isBlankPage(deleted.pages[spreadIndex - 1]!));
    assertSpreads(deleted.pages);
    assert.deepEqual(pages, before);
});

test("inserting before, between, inside or after multiple spreads preserves every pair", () => {
    const pages = makeBook();
    const before = structuredClone(pages);
    for (let after = 0; after < pages.length - 1; after++) {
        for (const count of [1, 2, 3, 4]) {
            const first = makeBlankPage();
            const result = insertBookPages(pages, first, after, count);
            assertSpreads(result.pages);
            const index = result.pages.findIndex(
                (page) => page.id === first.id,
            );
            const hasLaterSpread = result.pages
                .slice(index + count)
                .some((page) => page.slots[0]?.spread);
            assert.equal(
                result.spreadPaddingCount,
                Number(count % 2 !== 0 && hasLaterSpread),
            );
            assert.deepEqual(
                result.pages.filter((page) =>
                    pages.some((p) => p.id === page.id),
                ),
                pages,
            );
        }
    }
    assert.deepEqual(pages, before);
});

test("deleting before, between or after multiple spreads keeps all remaining content", () => {
    const pages = makeBook();
    const before = structuredClone(pages);
    for (let index = 1; index < pages.length - 1; index++) {
        const selected = pages[index]!;
        const result = deleteBookPage(pages, selected.id);
        assertSpreads(result.pages);
        const sourceId = selected.slots[0]?.spread?.sourcePageId;
        const retained = pages.filter((page) =>
            sourceId
                ? page.slots[0]?.spread?.sourcePageId !== sourceId
                : page.id !== selected.id,
        );
        assert.deepEqual(
            result.pages.filter((page) =>
                retained.some((p) => p.id === page.id),
            ),
            retained,
        );
        const newBlanks = result.pages.filter(
            (page) => !pages.some((p) => p.id === page.id),
        );
        assert.ok(newBlanks.every(isBlankPage));
        assert.equal(
            result.spreadPaddingCount,
            !sourceId && index < 16 ? 1 : 0,
        );
    }
    assert.deepEqual(pages, before);
});

test("reordering any page or full spread preserves pairs and reports all added blanks", () => {
    const pages = makeBook();
    const before = structuredClone(pages);
    for (let from = 1; from < pages.length - 1; from++) {
        for (let to = 1; to < pages.length - 1; to++) {
            const result = reorderBookPages(pages, from, to);
            assertSpreads(result.pages);
            for (const page of pages)
                assert.deepEqual(
                    result.pages.find((p) => p.id === page.id),
                    page,
                );
            const added = result.pages.filter(
                (page) => !pages.some((p) => p.id === page.id),
            );
            assert.ok(added.every(isBlankPage));
            assert.equal(result.spreadPaddingCount, added.length);
        }
    }
    assert.deepEqual(pages, before);
});

test("even insertions, deleting whole spreads and edits after the last spread need no notice", () => {
    const pages = makeBook();
    assert.equal(
        insertBookPages(pages, makeBlankPage(), 0, 2).spreadPaddingCount,
        0,
    );
    assert.equal(
        insertBookPages(pages, makeBlankPage(), 22).spreadPaddingCount,
        0,
    );
    assert.equal(deleteBookPage(pages, "page-4").spreadPaddingCount, 0);
    assert.equal(deleteBookPage(pages, "page-11").spreadPaddingCount, 0);
    assert.equal(reorderBookPages(pages, 20, 23).spreadPaddingCount, 0);
    assert.equal(reorderBookPages(pages, 4, 5).spreadPaddingCount, 0);
});

test("consecutive spreads stay intact through successive edits at both ends of the book", () => {
    let pages = makeBook(30, [2, 4, 6, 26]);
    const sourceIds = [2, 4, 6, 26].map((index) => pages[index]!.id);
    const insert = insertBookPages(pages, makeBlankPage(), 0, 3);
    assert.equal(insert.spreadPaddingCount, 1);
    pages = insert.pages;
    assertSpreads(pages);
    const move = reorderBookPages(
        pages,
        pages.findIndex((page) => page.id === "page-27"),
        pages.findIndex((page) => page.id === "page-2"),
    );
    pages = move.pages;
    assertSpreads(pages);
    const remove = deleteBookPage(pages, "page-1");
    assert.equal(remove.spreadPaddingCount, 1);
    pages = remove.pages;
    assertSpreads(pages);
    assert.deepEqual(
        pages
            .filter((page) => page.slots[0]?.spread?.side === "left")
            .map((page) => page.slots[0]!.spread!.sourcePageId)
            .sort(),
        sourceIds.sort(),
    );
});

test("books without full spreads retain ordinary page editing without a notice", () => {
    const pages = makeBook(30, []);
    for (const edit of [
        insertBookPages(pages, makeBlankPage(), 0),
        deleteBookPage(pages, "page-1"),
        reorderBookPages(pages, 1, 20),
    ]) {
        assert.equal(edit.spreadPaddingCount, 0);
        assertSpreads(edit.pages);
    }
});

test("limits reject the whole edit without a padding notice or damaged pairs", () => {
    const full = makeBook(100);
    for (const result of [
        insertBookPages(full, makeBlankPage(), 0),
        reorderBookPages(full, 1, 7),
        deleteBookPage(full, full[0]!.id),
        deleteBookPage(full, full.at(-1)!.id),
    ]) {
        assert.equal(result.pages, full);
        assert.equal(result.spreadPaddingCount, 0);
    }
    const minimum = makeBook(24);
    const rejected = deleteBookPage(minimum, minimum[4]!.id);
    assert.equal(rejected.pages, minimum);
    assert.equal(rejected.spreadPaddingCount, 0);
    const added = insertBookPages(makeBook(98), makeBlankPage(), 0);
    assert.equal(added.pages.length, 100);
    assert.equal(added.spreadPaddingCount, 1);
    const deleted = deleteBookPage(full, full[1]!.id);
    assert.equal(deleted.pages.length, 100);
    assert.equal(deleted.spreadPaddingCount, 1);
    assertSpreads(deleted.pages);
});

test("import overflow reports padding once and keeps multiple spreads aligned", () => {
    const pages = makeBook();
    const photos: Photo[] = Array.from({ length: 8 }, (_, index) => ({
        id: `added-${index}`,
        fileName: `${index}.jpg`,
        width: 1200,
        height: 800,
        dateTaken: index,
    }));
    for (const [index, count, expected] of [
        [1, 4, 1],
        [6, 4, 1],
        [1, 8, 0],
        [20, 4, 0],
        [4, 1, 1],
        [5, 1, 1],
    ] as const) {
        const notices: number[] = [];
        const result = placeImportedPhotos(
            pages,
            photos,
            photos.slice(0, count),
            { kind: "page", pageId: pages[index]!.id },
            (added) => notices.push(added),
        );
        assert.deepEqual(notices, expected ? [expected] : []);
        assertSpreads(result);
    }
});
