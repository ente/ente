import { expect, test, type Page } from "@playwright/test";
import {
    encryptBlob,
    encryptBox,
    encryptMetadataJSON,
    generateKey,
} from "ente-base/crypto/libsodium";
import type { BookState, Photo } from "../src/lib/types";

const png =
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jp1sAAAAASUVORK5CYII=";

const savedBook = (page: Page) =>
    page.evaluate(
        () =>
            new Promise<{
                book?: BookState;
                photos?: Photo[];
                originals: IDBValidKey[];
                thumbnails: number;
                previews: number;
            }>((resolve, reject) => {
                const open = indexedDB.open("photobook", 1);
                open.onerror = () =>
                    reject(
                        new Error("Unable to open photobook database", {
                            cause: open.error,
                        }),
                    );
                open.onsuccess = () => {
                    const db = open.result;
                    const tx = db.transaction([
                        "metadata",
                        "photo_blobs",
                        "thumbnails",
                        "previews",
                    ]);
                    const originals = tx
                        .objectStore("photo_blobs")
                        .getAllKeys();
                    const thumbnails = tx.objectStore("thumbnails").count();
                    const previews = tx.objectStore("previews").count();
                    const metadata = tx.objectStore("metadata");
                    const book = metadata.get("bookState") as IDBRequest<
                        BookState | undefined
                    >;
                    const photos = metadata.get("photos") as IDBRequest<
                        Photo[] | undefined
                    >;
                    tx.oncomplete = () => {
                        db.close();
                        resolve({
                            book: book.result,
                            photos: photos.result,
                            originals: originals.result,
                            thumbnails: thumbnails.result,
                            previews: previews.result,
                        });
                    };
                    tx.onerror = () => {
                        db.close();
                        reject(
                            new Error("Unable to read saved photobook", {
                                cause: tx.error,
                            }),
                        );
                    };
                };
            }),
    );

test("imports a PNG labeled as HEIC", async ({ page }) => {
    await page.goto("/");
    const chooserEvent = page.waitForEvent("filechooser");
    await page
        .getByRole("button", { name: "or upload photos from your device" })
        .first()
        .click();
    const chooser = await chooserEvent;
    await chooser.setFiles({
        name: "photo.heic",
        mimeType: "image/heic",
        buffer: Buffer.from(png, "base64"),
    });
    await expect
        .poll(async () => (await savedBook(page)).photos)
        .toMatchObject([{ fileName: "photo.heic", originalStatus: "ready" }]);
});

async function openThreePhotoBook(page: Page) {
    await page.goto("/");
    const chooserEvent = page.waitForEvent("filechooser");
    await page
        .getByRole("button", { name: "or upload photos from your device" })
        .first()
        .click();
    const chooser = await chooserEvent;
    await chooser.setFiles(
        ["cover.png", "first.png", "second.png"].map((name) => ({
            name,
            mimeType: "image/png",
            buffer: Buffer.from(png, "base64"),
        })),
    );
    await expect(page).toHaveURL(/\/app$/);
}

test("the front cover previews a steady full-photo shade while adding a title", async ({
    page,
}) => {
    await openThreePhotoBook(page);
    const spread = page.locator('[data-spread-index="0"]');
    const cover = spread.locator("[data-book-page]");
    const overlay = cover.locator("[data-cover-title-editor]");
    const shade = overlay.locator('[aria-hidden="true"]');
    const add = cover.getByRole("button", { name: "Add title…" });
    await cover.hover();
    await expect(overlay).toHaveCSS("opacity", "1");
    await expect(overlay).toHaveCSS("transition-duration", "0s");
    await expect(shade).toHaveCSS("background-color", "rgba(0, 0, 0, 0.44)");
    expect(await shade.boundingBox()).toEqual(await cover.boundingBox());
    await cover.click({ position: { x: 12, y: 12 } });
    await expect(overlay).toHaveCount(0);
    await expect(add).toHaveCount(0);
    await spread.click({ position: { x: 2, y: 2 } });
    await cover.hover();
    await add.click();
    const field = cover.getByRole("textbox", { name: "Cover title" });
    await field.fill("Summer");
    await field.press("Enter");
    await field.pressSequentially("by the sea");
    await field.press("Shift+Enter");
    await field.pressSequentially("2026");
    const title = "Summer\nby the sea\n2026";
    await expect(field).toHaveValue(title);
    await expect(field).toHaveCSS("color", "rgb(255, 255, 255)");
    await expect(shade).toHaveCSS("background-color", "rgba(0, 0, 0, 0.44)");
    await spread.click({ position: { x: 2, y: 2 } });
    await expect(overlay).toHaveCSS("opacity", "1");
    const editTitle = cover.getByRole("button", { name: "Edit cover title" });
    await expect(editTitle).toHaveJSProperty("textContent", title);
    await expect
        .poll(async () => (await savedBook(page)).book?.pages[0]?.coverTitle)
        .toBe(title);
    await editTitle.click();
    await field.fill("Summer\n2026");
    await expect(field).toHaveJSProperty("scrollTop", 0);
    const editingTop = (await field.boundingBox())!.y;
    await field.press("Control+Enter");
    expect((await editTitle.boundingBox())!.y).toBeCloseTo(editingTop, 1);
    await editTitle.click();
    await field.fill("");
    await field.press("Control+Enter");
    await page.mouse.move(0, 0);
    await expect(overlay).toHaveCSS("opacity", "0");
    await add.focus();
    await expect(overlay).toHaveCSS("opacity", "1");
});

test("replacing the cover photo keeps the title hint hidden until a fresh hover", async ({
    page,
}) => {
    await openThreePhotoBook(page);
    await page.getByRole("tab", { name: "Photos" }).click();
    const cover = page.locator('[data-spread-index="0"] [data-book-page]');
    const overlay = cover.locator("[data-cover-title-editor]");
    const galleryPhoto = page
        .locator("[data-gallery-photo]")
        .filter({
            has: page.getByRole("img", { name: "second.png", exact: true }),
        });
    const photoId = await galleryPhoto.getAttribute("data-gallery-photo");
    await galleryPhoto.dragTo(cover, { targetPosition: { x: 20, y: 20 } });
    await expect
        .poll(
            async () =>
                (await savedBook(page)).book?.pages[0]?.slots[0]?.photoId,
        )
        .toBe(photoId);
    await cover.hover();
    await expect(overlay).toHaveCSS("opacity", "0", { timeout: 2000 });
    const add = cover.getByRole("button", { name: "Add title…" });
    await expect(add).toHaveCSS("pointer-events", "none");
    await add.focus();
    await expect(overlay).toHaveCSS("opacity", "1");
    await add.blur();
    await galleryPhoto.hover();
    await cover.hover();
    await expect(overlay).toHaveCSS("opacity", "1");
    await add.click();
    await expect(
        cover.getByRole("textbox", { name: "Cover title" }),
    ).toBeFocused();
});

test("auto-laid-out pages cycle margins and restore captions after a two-page spread", async ({
    page,
}) => {
    await openThreePhotoBook(page);
    const spread = page.locator('[data-spread-index="2"]');
    const source = spread.locator("[data-book-page]").first();
    const margins = spread.getByRole("button", { name: /^Margins:/ });
    await spread.scrollIntoViewIfNeeded();
    await source.hover();
    const frame = source.locator('[draggable="true"][tabindex="-1"]');
    const defaultWidth = (await frame.boundingBox())!.width;
    await source
        .getByText("Add caption...", { exact: true })
        .last()
        .locator("..")
        .click();
    const input = source.getByRole("textbox");
    await input.fill("Kayaking");
    await input.press("Enter");
    await expect(margins).toHaveAccessibleName(
        "Margins: Default. Switch to Narrow",
    );
    await expect(margins).not.toHaveAttribute("title");
    await margins.click();
    await expect(source.getByText("Kayaking")).toHaveCount(0);
    await expect(margins).toHaveAccessibleName(
        "Margins: Narrow. Switch to Edge-to-edge",
    );
    const narrowWidth = (await frame.boundingBox())!.width;
    expect(narrowWidth).toBeGreaterThan(defaultWidth);
    expect(narrowWidth).toBeLessThan((await source.boundingBox())!.width);
    await margins.click();
    await expect(margins).toHaveAccessibleName(
        "Margins: Edge-to-edge. Switch to Two-page",
    );
    expect(await frame.boundingBox()).toEqual(await source.boundingBox());
    await margins.click();
    await expect(margins).toHaveCount(2);
    await expect
        .poll(async () => (await savedBook(page)).book?.pages[2]?.layoutVariant)
        .toBe("1-spread");
    await page.reload();
    await spread.scrollIntoViewIfNeeded();
    await spread.locator("[data-book-page]").last().hover();
    await expect(margins.last()).toHaveAccessibleName(
        "Margins: Two-page. Switch to Default",
    );
    await margins.last().click();
    await expect(margins).toHaveCount(1);
    await expect(source.getByText("Kayaking")).toBeVisible();
    await expect(margins).toHaveAccessibleName(
        "Margins: Default. Switch to Narrow",
    );
});

test("clearing the last photo on a narrow page restores its editable caption", async ({
    page,
}) => {
    await openThreePhotoBook(page);
    const spread = page.locator('[data-spread-index="2"]');
    const sheet = spread.locator("[data-book-page]").first();
    await sheet.hover();
    await sheet
        .getByText("Add caption...", { exact: true })
        .last()
        .locator("..")
        .click();
    const input = sheet.getByRole("textbox");
    await input.fill("Kayaking");
    await input.press("Enter");
    await spread
        .getByRole("button", { name: "Margins: Default. Switch to Narrow" })
        .click();
    const caption = sheet.getByText("Kayaking", { exact: true });
    await expect(caption).toHaveCount(0);
    await sheet.click();
    await page.getByRole("button", { name: "Remove photo from page" }).click();
    await expect(caption).toBeVisible();
    await caption.locator("..").click();
    await input.fill("On the river");
    await input.press("Enter");
    await sheet
        .getByText("On the river", { exact: true })
        .locator("..")
        .click();
    await input.fill("");
    await input.press("Enter");
    await expect
        .poll(async () => (await savedBook(page)).book?.pages[2]?.bottomCaption)
        .toBe("");
    await expect(
        sheet.getByText("Add caption...", { exact: true }),
    ).toHaveCount(0);
});

test("dropping a gallery photo on an edge-to-edge photo offers to keep both", async ({
    page,
}) => {
    await openThreePhotoBook(page);
    const spread = page.locator('[data-spread-index="2"]');
    const sheet = spread.locator("[data-book-page]").first();
    await sheet.hover();
    const margins = spread.getByRole("button", { name: /^Margins:/ });
    await margins.click();
    await margins.click();
    await page.getByRole("tab", { name: "Photos" }).click();
    const galleryPhoto = page.locator("[data-gallery-photo]").first();
    const slot = sheet.locator('[draggable="true"][tabindex="-1"]');
    const before = await savedBook(page);
    const expectedIds = [
        before.book!.pages[2]!.slots[0]!.photoId,
        before.photos![0]!.id,
    ].sort();
    await galleryPhoto.dragTo(slot);
    const dialog = page.getByRole("dialog", { name: "Add or replace photo?" });
    await expect(
        dialog.getByRole("button", { name: "Replace photo" }),
    ).toBeVisible();
    await dialog.getByRole("button", { name: "Add to page" }).click();
    await expect(slot).toHaveCount(2);
    await expect
        .poll(async () =>
            (await savedBook(page)).book?.pages[2]?.slots
                .map((s) => s.photoId)
                .sort(),
        )
        .toEqual(expectedIds);
});

async function openTwoPagePhoto(page: Page) {
    await openThreePhotoBook(page);
    const spread = page.locator('[data-spread-index="2"]');
    await spread.locator("[data-book-page]").first().hover();
    const margins = spread.getByRole("button", { name: /^Margins:/ });
    for (let i = 0; i < 3; i++) await margins.click();
    return spread;
}

test("either blank page offers paired deletion, and one Undo restores both", async ({
    page,
}) => {
    const spread = await openTwoPagePhoto(page);
    const openOptions = async (index: number) => {
        await spread.scrollIntoViewIfNeeded();
        await spread
            .locator("[data-book-page]")
            .nth(index - 2)
            .hover();
        await spread
            .getByRole("button", { name: `Page ${index} options`, exact: true })
            .click();
    };
    const blankSpread = page.locator('[data-spread-index="4"]');
    await blankSpread.scrollIntoViewIfNeeded();
    await blankSpread.locator("[data-book-page]").first().hover();
    await blankSpread.getByRole("button", { name: "Page 6 options" }).click();
    await expect(
        page.getByRole("menuitem", { name: "Delete pages 6–7" }),
    ).toBeDisabled();
    await page.keyboard.press("Escape");
    await openOptions(2);
    await page
        .getByRole("menuitem", { name: "Insert page before spread" })
        .click();
    const paddingNotice = page.getByRole("dialog", {
        name: "An extra page was added",
    });
    await paddingNotice.getByRole("button", { name: "Got it" }).click();
    await expect
        .poll(async () => (await savedBook(page)).book?.pages.length)
        .toBe(26);
    const original = (await savedBook(page)).book!.pages;
    const expected = [...original.slice(0, 2), ...original.slice(4)];
    const pairedDelete = page.getByRole("menuitem", {
        name: "Delete pages 2–3",
        exact: true,
    });
    for (const index of [2, 3]) {
        await openOptions(index);
        await pairedDelete.click();
        await expect
            .poll(async () => (await savedBook(page)).book?.pages)
            .toEqual(expected);
        await expect(paddingNotice).toBeHidden();
        await page.getByRole("button", { name: "Undo", exact: true }).click();
        await expect
            .poll(async () => (await savedBook(page)).book?.pages)
            .toEqual(original);
    }
});

test("Margins shows page agreement and new pages inherit individually selected edge-to-edge margins", async ({
    page,
}) => {
    await openThreePhotoBook(page);
    const toolbar = page.getByRole("navigation", { name: "Photobook tools" });
    const margins = toolbar.getByRole("button", {
        name: "Margins",
        exact: true,
    });
    const menu = page.getByRole("menu", { name: "Margins" });
    const edge = menu.getByRole("menuitemradio", { name: "Edge-to-edge" });
    await margins.click();
    await expect(
        menu.getByRole("menuitemradio", { name: "Default" }),
    ).toBeChecked();
    await page.keyboard.press("Escape");
    const setPageEdge = async (index: number) => {
        const spread = page.locator(`[data-spread-index="${index}"]`);
        await spread.locator("[data-book-page]").first().hover();
        await spread.getByRole("button", { name: /^Margins: Default/ }).click();
        await spread.getByRole("button", { name: /^Margins: Narrow/ }).click();
        await expect
            .poll(
                async () => (await savedBook(page)).book?.pages[index]?.margin,
            )
            .toBe("edge-to-edge");
    };
    await setPageEdge(1);
    await margins.click();
    await expect(
        menu.getByRole("menuitemradio", { checked: true }),
    ).toHaveCount(0);
    await page.keyboard.press("Escape");
    await setPageEdge(2);
    await page.reload();
    await margins.click();
    await expect(edge).toBeChecked();
    await expect(
        menu.getByRole("menuitemradio", { checked: true }),
    ).toHaveCount(1);
    await page.keyboard.press("Escape");

    const original = (await savedBook(page)).book!;
    await toolbar.getByRole("button", { name: "Add pages" }).click();
    await page
        .getByRole("dialog", { name: "Add pages" })
        .getByRole("button", { name: "Add 1 page" })
        .click();
    await expect
        .poll(async () => (await savedBook(page)).book?.pages.length)
        .toBe(original.pages.length + 2);
    const originalIds = new Set(original.pages.map((p) => p.id));
    const inserted = (await savedBook(page)).book!.pages.find(
        (p) => !originalIds.has(p.id),
    )!;
    const sheet = page.locator(`[data-book-page="${inserted.id}"]`);
    await page.getByRole("tab", { name: "Photos" }).click();
    const gallery = page.locator("[data-gallery-photo]");
    await gallery.first().dragTo(sheet);
    const slots = sheet.locator('[draggable="true"][tabindex="-1"]');
    await expect(slots).toHaveCount(1);
    await gallery.nth(1).dragTo(slots.first());
    await page
        .getByRole("dialog", { name: "Add or replace photo?" })
        .getByRole("button", { name: "Add to page" })
        .click();
    await expect
        .poll(
            async () =>
                (await savedBook(page)).book?.pages.find(
                    (p) => p.id === inserted.id,
                )?.slots.length,
        )
        .toBe(2);
    const filled = (await savedBook(page)).book!.pages.find(
        (p) => p.id === inserted.id,
    )!;
    expect(filled.margin).toBe("edge-to-edge");
    expect(Math.min(...filled.slots.map((s) => s.x))).toBeCloseTo(0);
    expect(Math.max(...filled.slots.map((s) => s.x + s.width))).toBeCloseTo(
        100,
    );
    expect(Math.min(...filled.slots.map((s) => s.y))).toBeCloseTo(0);
    expect(Math.max(...filled.slots.map((s) => s.y + s.height))).toBeCloseTo(
        100,
    );
});

test("the compact editor toolbar fits both book-wide controls beside Add pages", async ({
    page,
}) => {
    await page.setViewportSize({ width: 960, height: 900 });
    await openThreePhotoBook(page);
    const toolbar = page.getByRole("navigation", { name: "Photobook tools" });
    const buttons = ["Add pages", "Arrange", "Margins", "Undo"];
    const bounds = await Promise.all(
        buttons.map((name) =>
            toolbar.getByRole("button", { name, exact: true }).boundingBox(),
        ),
    );
    for (let i = 1; i < bounds.length; i++) {
        const previous = bounds[i - 1]!;
        const current = bounds[i]!;
        expect(current.y).toBe(previous.y);
        expect(current.x).toBeGreaterThanOrEqual(previous.x + previous.width);
    }
    const { y, height } = (await toolbar.boundingBox())!;
    for (const name of ["Arrange", "Margins"]) {
        await toolbar.getByRole("button", { name, exact: true }).click();
        const menu = page.getByRole("menu", { name, exact: true });
        const paper = menu.locator("..");
        await expect
            .poll(async () => (await paper.boundingBox())!.y - (y + height))
            .toBeCloseTo(6, 0);
        await menu.press("Escape");
    }
});

test("book layout samples at the page limit and undoes density and margins independently", async ({
    page,
}) => {
    await openTwoPagePhoto(page);
    await page.getByRole("tab", { name: "Photos" }).click();
    const chooser = page.waitForEvent("filechooser");
    await page
        .getByRole("tabpanel", { name: "Photos" })
        .getByRole("button", { name: "Add photos" })
        .click();
    await (
        await chooser
    ).setFiles(
        Array.from({ length: 100 }, (_, i) => ({
            name: `added-${i}.png`,
            mimeType: "image/png",
            buffer: Buffer.from(png, "base64"),
        })),
    );
    await expect
        .poll(async () => (await savedBook(page)).photos?.length)
        .toBe(103);
    const original = (await savedBook(page)).book!;
    const toolbar = page.getByRole("navigation", { name: "Photobook tools" });
    const arrange = toolbar.getByRole("button", {
        name: "Arrange",
        exact: true,
    });
    const margins = toolbar.getByRole("button", {
        name: "Margins",
        exact: true,
    });
    const arrangeMenu = page.getByRole("menu", { name: "Arrange" });
    const marginMenu = page.getByRole("menu", { name: "Margins" });
    const densityOption = (value: number | "auto") =>
        arrangeMenu.getByRole("menuitemradio", {
            name: value === "auto" ? "Auto" : `${value} per page`,
            exact: true,
        });
    const usedPhotos = (book: BookState) =>
        new Set(
            book.pages
                .flatMap((p) => p.slots.map((s) => s.photoId))
                .filter(Boolean),
        ).size;

    await arrange.click();
    await expect(arrangeMenu.getByRole("menuitemradio")).toHaveCount(5);
    await expect(densityOption("auto")).toBeChecked();
    await page.keyboard.press("ArrowDown");
    await expect(densityOption(1)).toBeFocused();
    await page.keyboard.press("Escape");
    await expect(arrange).toBeFocused();

    await arrange.press("Enter");
    await densityOption(1).click();
    await expect(arrangeMenu).toBeHidden();
    await expect
        .poll(async () => (await savedBook(page)).book?.photosPerPage)
        .toBe(1);
    const single = (await savedBook(page)).book!;
    expect(single.pages).toHaveLength(100);
    expect(usedPhotos(single)).toBe(98);
    expect(single.pages.slice(2, 4)).toEqual(original.pages.slice(2, 4));

    await margins.click();
    const narrowOption = marginMenu.getByRole("menuitemradio", {
        name: "Narrow",
    });
    await narrowOption.click();
    await expect(marginMenu).toBeHidden();
    await expect
        .poll(async () => (await savedBook(page)).book?.pages[1]?.margin)
        .toBe("narrow");
    const narrow = (await savedBook(page)).book!;
    expect(narrow.pages.slice(2, 4)).toEqual(original.pages.slice(2, 4));
    await margins.click();
    await expect(narrowOption).toBeChecked();
    await narrowOption.click();

    await arrange.click();
    await densityOption(2).click();
    await expect
        .poll(async () => (await savedBook(page)).book?.photosPerPage)
        .toBe(2);
    const double = (await savedBook(page)).book!;
    expect(double.pages).toHaveLength(56);
    expect(usedPhotos(double)).toBe(103);
    await arrange.click();
    await expect(densityOption(2)).toBeChecked();
    await densityOption(2).click();
    const undo = page.getByRole("button", { name: "Undo", exact: true });
    for (const previous of [narrow, single, original]) {
        await undo.click();
        await expect
            .poll(async () => (await savedBook(page)).book?.pages)
            .toEqual(previous.pages);
    }
    const redo = page.getByRole("button", { name: "Redo", exact: true });
    await redo.click();
    await expect
        .poll(async () => (await savedBook(page)).book?.photosPerPage)
        .toBe(1);
    await page.reload();
    await arrange.click();
    await expect(densityOption(1)).toBeChecked();
    for (const mode of [3, 4, "auto"] as const) {
        await densityOption(mode).click();
        await expect
            .poll(async () => (await savedBook(page)).book?.photosPerPage)
            .toBe(mode);
        if (mode !== "auto") await arrange.click();
    }
    for (const label of ["Edge-to-edge", "Default"]) {
        await margins.click();
        await marginMenu.getByRole("menuitemradio", { name: label }).click();
        await margins.click();
        await expect(
            marginMenu.getByRole("menuitemradio", { name: label }),
        ).toBeChecked();
        await page.keyboard.press("Escape");
        await expect(margins).toBeFocused();
    }
    expect((await savedBook(page)).book!.pages.slice(2, 4)).toEqual(
        original.pages.slice(2, 4),
    );
});

for (const from of ["gallery", "page"]) {
    test(`dragging a photo from the ${from} highlights the whole two-page drop target`, async ({
        page,
    }) => {
        const spread = await openTwoPagePhoto(page);
        if (from === "gallery")
            await page.getByRole("tab", { name: "Photos" }).click();
        const photo =
            from === "gallery"
                ? page.locator("[data-gallery-photo]").first()
                : page
                      .locator(
                          '[data-spread-index="1"] [data-book-page] [draggable="true"][tabindex="-1"]',
                      )
                      .first();
        const photoId =
            from === "gallery"
                ? await photo.getAttribute("data-gallery-photo")
                : (await savedBook(page)).book!.pages[1]!.slots[0]!.photoId;
        const outline = spread.locator("[data-full-spread-selection]");
        await photo.hover();
        await page.mouse.down();
        const source = (await photo.boundingBox())!;
        await page.mouse.move(
            source.x + source.width / 2 + 12,
            source.y + source.height / 2,
            { steps: 4 },
        );
        await spread.scrollIntoViewIfNeeded();
        const sheets = spread.locator("[data-book-page]");
        const left = (await sheets.first().boundingBox())!;
        const right = (await sheets.last().boundingBox())!;
        const y = left.y + left.height / 2;
        for (const x of [
            left.x + left.width / 2,
            (left.x + left.width + right.x) / 2,
            right.x + right.width / 2,
        ]) {
            await page.mouse.move(x, y, { steps: 4 });
            await expect(outline).toHaveCSS("outline-style", "dashed");
            await expect(outline).toHaveCSS("opacity", "1");
            const bounds = (await outline.boundingBox())!;
            expect(bounds.x).toBeCloseTo(left.x, 0);
            expect(bounds.x + bounds.width).toBeCloseTo(
                right.x + right.width,
                0,
            );
        }
        await page.mouse.move(right.x + right.width + 10, y, { steps: 4 });
        await expect(outline).toHaveCSS("opacity", "0");
        await page.mouse.move(right.x + right.width / 2, y, { steps: 4 });
        await page.mouse.up();
        await expect(outline).toHaveCSS("opacity", "0");
        await expect
            .poll(async () =>
                (await savedBook(page)).book?.pages
                    .slice(2, 4)
                    .map((p) => p.slots[0]?.photoId),
            )
            .toEqual([photoId, photoId]);
    });
}

test("dragging either half reorders a two-page photo with one outline", async ({
    page,
}) => {
    const spread = await openTwoPagePhoto(page);
    const sheets = spread.locator("[data-book-page]");
    const ids = await sheets.evaluateAll((els) =>
        els.map((el) => el.getAttribute("data-book-page")),
    );
    const outline = spread.locator("[data-full-spread-selection]");
    const target = page
        .locator('[data-spread-index="3"] [data-book-page]')
        .last();
    for (const side of [0, 1]) {
        const handle = spread.locator("[data-spread-handle]").nth(side);
        await handle.hover();
        await page.mouse.down();
        await expect(outline).toHaveCSS("opacity", "1");
        await expect(outline).toHaveCSS("outline-style", "solid");
        await expect(outline).toHaveCSS("outline-color", "rgb(8, 194, 37)");
        const left = (await sheets.first().boundingBox())!;
        const right = (await sheets.last().boundingBox())!;
        const border = (await outline.boundingBox())!;
        expect(border.x).toBeCloseTo(left.x, 0);
        expect(border.x + border.width).toBeCloseTo(right.x + right.width, 0);
        const half = side === 0 ? left : right;
        await page.mouse.move(
            half.x + half.width / 2 + 14,
            half.y + half.height / 2,
            { steps: 4 },
        );
        await expect(outline).toHaveCSS("opacity", "1");
        await target.scrollIntoViewIfNeeded();
        const dest = (await target.boundingBox())!;
        await page.mouse.move(
            dest.x + dest.width / 2,
            dest.y + dest.height / 2,
            { steps: 4 },
        );
        await page.mouse.up();
        await expect
            .poll(async () =>
                (await savedBook(page)).book?.pages
                    .slice(4, 6)
                    .map((p) => p.id),
            )
            .toEqual(ids);
        await expect(
            page.locator('[data-spread-index="3"] [data-spread-handle]'),
        ).toHaveCount(2);
        if (side === 0) {
            await page
                .getByRole("button", { name: "Undo", exact: true })
                .click();
            await expect(spread.locator("[data-spread-handle]")).toHaveCount(2);
        }
    }
});

test("albums with unused photos open directly in the editor's Photos tab", async ({
    page,
}) => {
    await page.goto("/");
    const chooser = page.waitForEvent("filechooser");
    await page
        .getByRole("button", { name: "or upload photos from your device" })
        .first()
        .click();
    const buffer = Buffer.from(png, "base64");
    const files = Array.from({ length: 224 }, (_, i) => ({
        name: `photo-${i}.png`,
        mimeType: "image/png",
        buffer,
    }));
    await (await chooser).setFiles(files);
    await expect(
        page.getByRole("tab", { name: "Photos", selected: true }),
    ).toBeVisible();
    const photos = page.getByRole("tabpanel", { name: "Photos" });
    await expect(photos.locator("[data-gallery-photo]")).toHaveCount(
        files.length,
    );
    const unused = photos
        .locator("[data-gallery-photo]")
        .filter({ hasText: "Unused" })
        .first();
    const photoId = await unused.getAttribute("data-gallery-photo");
    const firstPage = page.locator('[data-spread-index="1"] [data-book-page]');
    await unused.dragTo(
        firstPage.locator('[draggable="true"][tabindex="-1"]').first(),
    );
    await expect(
        photos.locator(`[data-gallery-photo="${photoId}"]`),
    ).toHaveText("1");
});

test("local imports list skipped files and show photos in date order", async ({
    page,
}) => {
    await page.goto("/");
    const upload = page
        .getByRole("button", { name: "or upload photos from your device" })
        .first();
    await expect(upload).toBeEnabled();
    const dataTransfer = await page.evaluateHandle((base64) => {
        const png = Uint8Array.from(atob(base64), (char) => char.charCodeAt(0));
        const transfer = new DataTransfer();
        transfer.items.add(
            new File([png], "later.png", { lastModified: 2000 }),
        );
        transfer.items.add(
            new File([png], "earlier.png", { lastModified: 1000 }),
        );
        for (let i = 1; i <= 21; i++) {
            transfer.items.add(
                new File([png], `middle-${i}.png`, { lastModified: 1000 + i }),
            );
        }
        transfer.items.add(new File(["raw"], "unsupported.NEF"));
        transfer.items.add(new File(["broken"], "unreadable.jpg"));
        return transfer;
    }, png);
    await upload.dispatchEvent("drop", { dataTransfer });
    await dataTransfer.dispose();
    const dialog = page.getByRole("dialog", { name: "2 photos skipped" });
    await expect(dialog.getByRole("listitem")).toHaveText([
        "unsupported.NEF",
        "unreadable.jpg",
    ]);
    await dialog.getByRole("button", { name: "Got it" }).click();
    await page.getByRole("tab", { name: "Photos" }).click();
    const photos = page.locator("[data-gallery-photo]");
    await expect(photos).toHaveCount(23);
    await expect(photos.first()).toHaveAttribute(
        "aria-label",
        "earlier.png · Cover",
    );
    await expect(photos.last()).toHaveAttribute(
        "aria-label",
        "later.png · Page 22",
    );
});

test("landing drops import photos and gallery imports retain all 600 additions at the page limit", async ({
    page,
}) => {
    await page.goto("/");
    const upload = page
        .getByRole("button", { name: "or upload photos from your device" })
        .first();
    await expect(upload).toBeEnabled();
    const dataTransfer = await page.evaluateHandle((base64) => {
        const data = Uint8Array.from(atob(base64), (char) =>
            char.charCodeAt(0),
        );
        const transfer = new DataTransfer();
        transfer.items.add(
            new File([data], "cover.png", { type: "image/png" }),
        );
        return transfer;
    }, png);
    await upload.dispatchEvent("dragover", { dataTransfer });
    const dropPrompt = page.getByRole("status");
    await expect(dropPrompt).toContainText("Drop your photos here");
    await expect(dropPrompt).toBeVisible();
    await upload.dispatchEvent("dragleave", { dataTransfer });
    await expect(dropPrompt).toBeHidden();
    await upload.dispatchEvent("dragover", { dataTransfer });
    await upload.dispatchEvent("drop", { dataTransfer });
    await dataTransfer.dispose();
    await expect(page).toHaveURL(/\/app$/);
    await page.getByRole("tab", { name: "Photos" }).click();
    const gallery = page.locator("[data-gallery-photo] img");
    await expect(gallery).toHaveCount(1);
    await expect(gallery).toHaveAttribute("alt", "cover.png");
    await expect
        .poll(async () => (await savedBook(page)).photos?.length)
        .toBe(1);
    await page.reload();

    await page.getByRole("button", { name: "Add pages", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: "Add pages" });
    await dialog.getByRole("combobox", { name: "Number of pages" }).click();
    await page.getByRole("option", { name: "76 pages", exact: true }).click();
    await dialog.getByRole("button", { name: "Add 76 pages" }).click();
    await expect
        .poll(async () => (await savedBook(page)).book?.pages.length)
        .toBe(100);
    const original = await savedBook(page);
    await page.getByRole("tab", { name: "Photos" }).click();
    const chooserEvent = page.waitForEvent("filechooser");
    await page
        .getByRole("tabpanel", { name: "Photos" })
        .getByRole("button", { name: "Add photos" })
        .click();
    const chooser = await chooserEvent;
    const additions = Array.from({ length: 600 }, (_, index) => ({
        name: `added-${index}.png`,
        mimeType: "image/png",
        buffer: Buffer.from(png, "base64"),
    }));
    await chooser.setFiles(additions);
    await expect(gallery).toHaveCount(601);
    const names = ["cover.png", ...additions.map(({ name }) => name)];
    expect(
        await gallery.evaluateAll((images) =>
            images.map((img) => img.getAttribute("alt")),
        ),
    ).toEqual(names);
    await expect
        .poll(async () =>
            (await savedBook(page)).photos?.map((photo) => photo.fileName),
        )
        .toEqual(names);
    const saved = await savedBook(page);
    await expect(gallery.nth(1)).toBeInViewport();
    await expect(page.locator("[data-gallery-photo]").nth(1)).toHaveText(
        "Unused",
    );
    expect(saved.book?.pages).toEqual(original.book?.pages);
    expect(saved.photos?.[0]).toEqual(original.photos?.[0]);
    expect(new Set(saved.photos?.map((photo) => photo.id)).size).toBe(601);

    await page.reload();
    await page.getByRole("tab", { name: "Photos" }).click();
    await expect(gallery).toHaveCount(601);
    expect(
        await gallery.evaluateAll((images) =>
            images.map((img) => img.getAttribute("alt")),
        ),
    ).toEqual(names);
});

const albumFileOrigin = "https://{photobook-albums.ente.com,storage.test}";

async function photosAlbum(page: Page) {
    const key = await generateKey();
    const collectionKey = await generateKey();
    const fileKey = await generateKey();
    const album = await encryptBox(collectionKey, key);
    const file = await encryptBox(fileKey, collectionKey);
    const metadata = await encryptMetadataJSON(
        {
            fileType: 0,
            title: "Holiday.png",
            creationTime: 1000000,
            modificationTime: 1000000,
        },
        fileKey,
    );
    const photo = await encryptBlob(png, fileKey);
    const expiresAt = Date.now() + 7 * 86400000;
    const requests: string[] = [];
    const headers = { "Access-Control-Allow-Origin": "*" };
    await page.route("**/photobook/redeem", async (route) => {
        expect(route.request().postDataJSON()).toEqual({ code: "fixture" });
        requests.push("redeem");
        await route.fulfill({
            headers,
            json: {
                accessToken: "photobook_fixture",
                expiresAt: expiresAt * 1000,
                encryptedKey: album.encryptedData,
                keyDecryptionNonce: album.nonce,
            },
        });
    });
    const image = { decryptionHeader: photo.decryptionHeader };
    const diff = [
        {
            id: 1,
            ownerID: 2,
            collectionID: 3,
            encryptedKey: file.encryptedData,
            keyDecryptionNonce: file.nonce,
            file: image,
            thumbnail: image,
            metadata,
            updationTime: 1,
        },
    ];
    await page.route("**/photobook/diff?*", async (route) => {
        expect(route.request().headers()["x-auth-access-token"]).toBe(
            "photobook_fixture",
        );
        requests.push("diff");
        await route.fulfill({ headers, json: { diff, hasMore: false } });
    });
    await page.route("**/photobook/files/*/v3/1", async (route) => {
        expect(route.request().headers()["x-auth-access-token"]).toBe(
            "photobook_fixture",
        );
        const path = route.request().url().includes("/thumbnail/")
            ? "preview"
            : "download";
        await route.fulfill({
            headers,
            json: { url: `https://storage.test/${path}/1` },
        });
    });
    await page.route(`${albumFileOrigin}/**`, async (route) => {
        const url = new URL(route.request().url());
        expect(route.request().headers()["x-auth-access-token"]).toBe(
            url.hostname === "storage.test" ? undefined : "photobook_fixture",
        );
        requests.push(url.pathname.split("/")[1]!);
        await route.fulfill({
            headers,
            body: Buffer.from(photo.encryptedData, "base64"),
        });
    });
    const url = `/app#${new URLSearchParams({ code: "fixture", key })}`;
    return { url, expiresAt, requests, diff, collectionKey, photo };
}

test("a pasted album link survives a full editor navigation on a slow connection", async ({
    page,
}) => {
    const { diff, collectionKey, photo } = await photosAlbum(page);
    const link = "https://albums.ente.com/?t=public_fixture";
    const album = Promise.withResolvers<undefined>();
    const requests: string[] = [];
    await page.route("**/public-collection/info", async (route) => {
        requests.push(route.request().headers()["x-auth-access-token"]!);
        await album.promise;
        await route.fulfill({
            json: {
                referralCode: "",
                collection: {
                    id: 3,
                    owner: { id: 2 },
                    type: "album",
                    updationTime: 1,
                    publicURLs: [
                        {
                            url: link,
                            deviceLimit: 0,
                            validTill: 0,
                            enableDownload: true,
                        },
                    ],
                },
            },
        });
    });
    await page.route("**/public-collection/diff?*", (route) =>
        route.fulfill({ json: { diff, hasMore: false } }),
    );
    await page.route("https://public-albums.ente.com/**", (route) =>
        route.fulfill({ body: Buffer.from(photo.encryptedData, "base64") }),
    );
    await page.route("**/public-collection/files/*/v3/1", (route) =>
        route.fulfill({ json: { url: "https://storage.test/album/1" } }),
    );
    const editorNavigation = page.waitForRequest(
        (req) =>
            req.isNavigationRequest() && new URL(req.url()).pathname === "/app",
    );
    await page.route("**/_next/static/chunks/pages/app-*.js", async (route) => {
        await editorNavigation;
        await route.continue();
    });
    await page.goto("/");
    await page
        .getByRole("textbox", { name: "Ente album link" })
        .first()
        .fill(
            link + "#" + Buffer.from(collectionKey, "base64").toString("hex"),
        );
    await page
        .getByRole("button", { name: "Start", exact: true })
        .first()
        .click();
    expect(new URL((await editorNavigation).url()).search).toBe("");
    try {
        await expect(
            page.getByRole("progressbar", { name: "Import progress" }),
        ).toBeVisible();
        await expect(page).toHaveURL(/\/app$/);
    } finally {
        album.resolve(undefined);
    }
    await expect(page.locator('[data-workspace-view="edit"]')).toBeVisible();
    await expect
        .poll(async () => (await savedBook(page)).photos)
        .toMatchObject([{ fileName: "Holiday.png", originalStatus: "ready" }]);
    expect(requests).toEqual(["public_fixture"]);
});

test("unreadable album metadata counts as a skipped photo without a filename", async ({
    page,
}) => {
    const { url, diff } = await photosAlbum(page);
    diff.push({
        ...diff[0]!,
        id: 2,
        metadata: await encryptMetadataJSON({}, await generateKey()),
    });
    await page.goto(url);
    const warning = page.getByRole("dialog", { name: "1 photo skipped" });
    await expect(
        warning.getByText(/We couldn't load these photos/),
    ).toBeVisible();
    await expect(warning.getByRole("listitem")).toHaveCount(0);
    await warning.getByRole("button", { name: "Got it" }).click();
    expect((await savedBook(page)).photos).toMatchObject([
        { fileName: "Holiday.png" },
    ]);
});

test("original download updates do not postpone a pending cover title save", async ({
    page,
}) => {
    const { url } = await photosAlbum(page);
    const download = Promise.withResolvers<undefined>();
    await page.route(`${albumFileOrigin}/download/**`, async (route) => {
        await download.promise;
        await route.fulfill({ status: 503 });
    });
    await page.clock.install();
    await page.goto(url);
    const cover = page.locator('[data-spread-index="0"]');
    await cover.locator("[data-book-page]").last().hover();
    await page.clock.pauseAt((await page.evaluate(() => Date.now())) + 1000);
    await cover.getByRole("button", { name: "Add title…" }).click();
    const title = cover.getByRole("textbox", { name: "Cover title" });
    await title.fill("Holiday");
    await title.press("Tab");
    await page.clock.runFor(300);
    download.resolve(undefined);
    await expect(
        page.getByRole("dialog", { name: "1 photo can’t be used" }),
    ).toBeVisible();
    await page.clock.runFor(300);
    await expect
        .poll(async () => (await savedBook(page)).book?.pages[0]?.coverTitle)
        .toBe("Holiday");
    expect((await savedBook(page)).photos?.[0]?.originalStatus).toBe("failed");
});

test("delivery can be checked after dismissing an import warning", async ({
    page,
}) => {
    const { url } = await photosAlbum(page);
    await page.route(`${albumFileOrigin}/download/**`, (route) =>
        route.fulfill({ status: 503 }),
    );
    await page.goto(url);
    const warning = page.getByRole("dialog", { name: "1 photo can’t be used" });
    const delivery = page.getByRole("dialog", { name: "Check delivery" });
    await expect(warning).toBeVisible();
    await warning.getByRole("button", { name: "Close" }).click();
    await expect(warning).toBeHidden();
    const checkDelivery = page.getByRole("button", {
        name: "Check delivery",
        exact: true,
    });
    await checkDelivery.click();
    await expect(delivery).toBeVisible();
    await delivery.getByRole("button", { name: "Close" }).click();
    await expect(delivery).toBeHidden();
    await checkDelivery.click();
    await expect(delivery).toBeVisible();
});

test("Photos opens Edit directly and saves the original for use after expiry", async ({
    page,
}) => {
    const { url, expiresAt, requests } = await photosAlbum(page);
    const redeem = Promise.withResolvers<undefined>();
    await page.route("**/photobook/redeem", async (route) => {
        await redeem.promise;
        await route.fallback();
    });
    await page.goto(url);
    await expect(page).toHaveURL(/\/app$/);
    await expect(
        page.getByRole("heading", {
            name: "Loading your photos...",
            exact: true,
        }),
    ).toBeVisible();
    redeem.resolve(undefined);
    await expect(page.locator('[data-workspace-view="edit"]')).toBeVisible();
    await expect(page.getByText(/Album access/)).toHaveCount(0);
    await expect
        .poll(async () => (await savedBook(page)).photos)
        .toMatchObject([{ fileName: "Holiday.png", originalStatus: "ready" }]);
    const saved = await savedBook(page);
    expect(saved.photos?.[0]?.enteOriginal).toBeUndefined();
    expect(saved.thumbnails).toBe(1);
    expect(saved.previews).toBe(1);
    expect(saved.book?.albumAccessExpiresAt).toEqual(expiresAt);
    await page.clock.setFixedTime(expiresAt + 1000);
    await page.reload();
    await expect(page.locator('[data-workspace-view="edit"]')).toBeVisible();
    await expect(page.getByText(/Album access/)).toHaveCount(0);
    await page.getByRole("button", { name: "Preview", exact: true }).click();
    await expect(page.locator('[data-workspace-view="results"]')).toBeVisible();
    expect(requests).toEqual(["redeem", "diff", "preview", "download"]);
});

test("retrying a Photos import reuses the redeemed token", async ({ page }) => {
    const { url, requests } = await photosAlbum(page);
    await page.route(
        "**/photobook/diff?*",
        (route) =>
            route.fulfill({
                status: 503,
                headers: { "Access-Control-Allow-Origin": "*" },
            }),
        { times: 1 },
    );
    await page.goto(url);
    await page.getByRole("button", { name: "Try again" }).click();
    await expect(page.locator('[data-workspace-view="edit"]')).toBeVisible();
    expect(requests.filter((request) => request === "redeem")).toHaveLength(1);
});

test("cancelling or failing a Photos import preserves the saved book", async ({
    page,
}) => {
    const { url } = await photosAlbum(page);
    await page.goto(url);
    await expect(page.locator('[data-workspace-view="edit"]')).toBeVisible();
    await expect
        .poll(async () => (await savedBook(page)).photos?.[0]?.originalStatus)
        .toBe("ready");
    const before = await savedBook(page);
    await page.goto(url);
    await page
        .getByRole("button", { name: "Continue existing photobook" })
        .click();
    await expect(page.locator('[data-workspace-view="edit"]')).toBeVisible();
    await page.route(`${albumFileOrigin}/preview/**`, (route) =>
        route.fulfill({ status: 503 }),
    );
    await page.goto(url);
    await page.getByRole("button", { name: "Replace book" }).click();
    await expect(page.getByText("Couldn't import your photos")).toBeVisible();
    await page.reload();
    await expect(page.locator('[data-workspace-view="edit"]')).toBeVisible();
    expect(await savedBook(page)).toEqual(before);
});

test("local uploads only replace a saved book after confirmation and a successful import", async ({
    page,
}) => {
    const edit = page.locator('[data-workspace-view="edit"]');
    const { url } = await photosAlbum(page);
    await page.goto(url);
    await expect(edit).toBeVisible();
    await expect
        .poll(async () => (await savedBook(page)).photos?.[0]?.originalStatus)
        .toBe("ready");
    const before = await savedBook(page);
    const upload = page
        .getByRole("button", { name: "or upload photos from your device" })
        .first();
    const choosePhoto = async () => {
        await page.goto("/");
        const chooserEvent = page.waitForEvent("filechooser");
        await upload.click();
        const chooser = await chooserEvent;
        await chooser.setFiles({
            name: "replacement.png",
            mimeType: "image/png",
            buffer: Buffer.from(png, "base64"),
        });
    };
    const replace = page.getByRole("button", { name: "Replace book" });

    await choosePhoto();
    await page
        .getByRole("button", { name: "Continue existing photobook" })
        .click();
    await expect(edit).toBeVisible();
    expect(await savedBook(page)).toEqual(before);

    await page.goto("/");
    await expect(upload).toBeEnabled();
    const dataTransfer = await page.evaluateHandle(() => {
        const transfer = new DataTransfer();
        transfer.items.add(new File(["broken"], "unreadable.jpg"));
        return transfer;
    });
    await upload.dispatchEvent("drop", { dataTransfer });
    await dataTransfer.dispose();
    await replace.click();
    await expect(page.getByText("Couldn't import your photos")).toBeVisible();
    await page.reload();
    await expect(edit).toBeVisible();
    expect(await savedBook(page)).toEqual(before);

    await choosePhoto();
    await replace.click();
    await expect(edit).toBeVisible();
    await page.reload();
    await expect(edit).toBeVisible();
    const after = await savedBook(page);
    expect(after.book?.draftID).toBeTruthy();
    expect(after.book?.draftID).not.toBe(before.book?.draftID);
    expect(after.photos).toMatchObject([{ fileName: "replacement.png" }]);
    expect(after.originals).toEqual([after.photos![0]!.id]);
    expect(after.thumbnails).toBe(1);
    expect(after.previews).toBe(1);
});

test("expiry keeps the preview and blocks printing a missing original", async ({
    page,
}) => {
    const { url, expiresAt } = await photosAlbum(page);
    let attempts = 0;
    await page.route(`${albumFileOrigin}/download/**`, (route) => {
        attempts++;
        return route.fulfill({ status: 503 });
    });
    await page.goto(url);
    await expect(page.locator('[data-workspace-view="edit"]')).toBeVisible();
    await expect
        .poll(async () => (await savedBook(page)).photos?.[0]?.originalStatus)
        .toBe("failed");
    const draft = await savedBook(page);
    expect(draft.thumbnails).toBe(1);
    expect(draft.previews).toBe(0);
    expect(draft.book?.albumAccessExpiresAt).toBe(expiresAt);
    expect(draft.photos?.[0]?.enteOriginal).toBeDefined();
    expect(draft.photos?.[0]?.enteOriginal).not.toHaveProperty(
        "photobookExpiresAt",
    );
    await page.clock.setFixedTime(expiresAt + 1000);
    await page.reload();
    const dialog = page.getByRole("dialog", { name: "1 photo can’t be used" });
    await expect(
        dialog.getByText("Remove or replace this photo to print."),
    ).toBeVisible();
    await expect(page.getByText(/album access|expir/i)).toHaveCount(0);
    await dialog.getByRole("button", { name: "Keep editing" }).click();
    await page.getByRole("button", { name: "Preview", exact: true }).click();
    await expect(
        page.locator('[data-workspace-view="results"] canvas').first(),
    ).toBeAttached();
    await page
        .getByRole("button", {
            name: "Download the full-resolution print file",
        })
        .click();
    await expect(dialog.getByRole("listitem")).toHaveText("Holiday.png");
    expect(attempts).toBe(1);
    await page.setViewportSize({ width: 390, height: 844 });
    await expect(dialog.getByText("Remove this photo to print.")).toBeVisible();
    await dialog.getByText("Close", { exact: true }).click();
    await expect(dialog).toBeHidden();
});

test.describe("mobile photobook preview", () => {
    test.use({ viewport: { width: 393, height: 852 }, hasTouch: true });

    test("Edit points back to Ente Photos after reloading a book started from Photos", async ({
        page,
    }) => {
        const { url } = await photosAlbum(page);
        await page.goto(url);
        const edit = page.getByRole("button", { name: "Edit", exact: true });
        await expect(edit).toBeVisible();
        const footerButtons = page.getByRole("contentinfo").getByRole("button");
        await expect(footerButtons.first()).toHaveAccessibleName("Reset");
        await expect(footerButtons.last()).toHaveAccessibleName("Edit");
        await page.reload();
        await edit.click();
        await expect(
            page.getByRole("dialog", { name: "Edit on desktop" }),
        ).toHaveAccessibleDescription(
            "Open Ente Photos on your computer, go to the album and make your photobook there to arrange photos, change layouts and edit page text.",
        );
    });

    test("one tap opens the cover and Continue opens delivery", async ({
        page,
    }) => {
        const { url } = await photosAlbum(page);
        await page.clock.install();
        await page.goto(url);
        const preview = page.getByRole("main", { name: /Photobook preview/ });
        await expect(preview).toHaveAccessibleName("Photobook preview: Cover");
        await page.clock.fastForward(10_000);
        await expect(
            page.getByRole("dialog", { name: "Check delivery" }),
        ).toBeHidden();
        await expect(
            preview.getByRole("button", { name: "Previous spread" }),
        ).toBeDisabled();
        const cover = await preview
            .locator('[data-preview-cover="front"]:visible')
            .boundingBox();
        if (!cover) throw new Error("Front cover is not visible");
        await page.touchscreen.tap(
            cover.x + cover.width * 0.75,
            cover.y + cover.height / 2,
        );
        await page.clock.runFor(1200);
        await expect(preview).toHaveAccessibleName("Photobook preview: 1");
        await page.getByRole("button", { name: "Continue", exact: true }).tap();
        await expect(
            page
                .getByRole("dialog", { name: "Choose a destination" })
                .getByRole("combobox", { name: "Country or region" }),
        ).toBeVisible();
    });
});
