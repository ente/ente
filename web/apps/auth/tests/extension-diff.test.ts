import { expect, test } from "vitest";
import { applyDiffPage } from "../src/services/extension-diff";

const change = (id: string, updatedAt: number) => ({
    id,
    updatedAt,
    isDeleted: false,
    encryptedData: "encrypted",
    header: "header",
});

test("rejects any row at or before the saved cursor", () => {
    for (const stale of [9, 10])
        expect(() =>
            applyDiffPage(
                new Map(),
                [change("a", 11), change("b", stale)],
                10,
                2,
            ),
        ).toThrow("Invalid Auth sync cursor");
});

test("a full or tied page advances to its maximum timestamp", () => {
    for (const rows of [
        [change("a", 1000), change("b", 11)],
        [change("a", 11), change("b", 1000), change("c", 1000)],
        [change("a", 11), change("b", 11)],
    ]) {
        const expected = Math.max(...rows.map((row) => row.updatedAt));
        const page = applyDiffPage(new Map(), rows, 10, 2);
        expect(page.hasMore).toBe(true);
        expect(page.nextCursor).toBe(expected);
    }
});

test("a deletion removes the entity and advances the cursor without changing the saved snapshot", () => {
    const saved = applyDiffPage(
        new Map(),
        [change("a", 1), change("b", 2)],
        0,
        3,
    );
    const deleted = {
        id: "a",
        updatedAt: 5,
        isDeleted: true,
        encryptedData: null,
        header: null,
    };
    const page = applyDiffPage(saved.entities, [deleted], saved.nextCursor, 3);
    expect([...page.entities.keys()]).toEqual(["b"]);
    expect(saved.entities.has("a")).toBe(true);
    expect(page.nextCursor).toBe(5);
});

test("a short last page advances to its maximum timestamp and an empty page keeps it", () => {
    const page = applyDiffPage(
        new Map(),
        [change("a", 30), change("b", 20)],
        10,
        3,
    );
    expect(page.hasMore).toBe(false);
    expect(page.nextCursor).toBe(30);
    const empty = applyDiffPage(page.entities, [], page.nextCursor, 3);
    expect(empty.hasMore).toBe(false);
    expect(empty.nextCursor).toBe(30);
});
