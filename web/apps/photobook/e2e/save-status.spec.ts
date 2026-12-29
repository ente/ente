import { expect, test, type Page } from "@playwright/test";
import { makeBlankPage } from "../src/lib/bookPages";
import { SPINE_TITLE_ENABLED } from "../src/lib/spineTitle";
import type { BookState, Photo } from "../src/lib/types";

declare global {
    interface Window {
        photobookSaveLabels: string[];
        photobookSpinnerShown: boolean;
        photobookSaveTest: {
            heldTitles: string[];
            startedTitles: string[];
            failedTitle: string | null;
        };
    }
}

async function importTestPhotos(page: Page) {
    await page.goto("/");
    const chooserEvent = page.waitForEvent("filechooser");
    await page
        .getByRole("button", { name: "or upload photos from your device" })
        .first()
        .click();
    const chooser = await chooserEvent;
    await chooser.setFiles(
        ["cover.png", "interior.png"].map((name) => ({
            name,
            mimeType: "image/png",
            buffer: Buffer.from(
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jp1sAAAAASUVORK5CYII=",
                "base64",
            ),
        })),
    );
    await expect(page).toHaveURL(/\/app$/);
}

function readSavedBook(page: Page) {
    return page.evaluate(
        () =>
            new Promise<BookState>((resolve, reject) => {
                const request = indexedDB.open("photobook", 1);
                request.onerror = () => reject(request.error!);
                request.onsuccess = () => {
                    const db = request.result;
                    const read = db
                        .transaction("metadata")
                        .objectStore("metadata")
                        .get("bookState");
                    db.close();
                    read.onerror = () => reject(read.error!);
                    read.onsuccess = () => resolve(read.result as BookState);
                };
            }),
    );
}

test("save status waits for the latest draft and never confirms a failed write", async ({
    page,
}) => {
    await importTestPhotos(page);
    const coverSpread = page.locator('[data-spread-index="0"]');
    const cover = coverSpread.locator("[data-book-page]").last();
    await cover.hover();
    await expect(
        coverSpread.getByRole("button", { name: /^Layout / }),
    ).toHaveCount(0);
    const editCoverTitle = async (next: string) => {
        await cover.hover();
        await cover
            .getByRole("button", { name: /^(Add title…|Edit cover title)$/ })
            .click();
        const input = cover.getByRole("textbox");
        await input.fill(next);
        await input.press("Tab");
    };
    const tools = page.getByRole("navigation", { name: "Photobook tools" });
    const save = tools.getByRole("button", { name: "Save", exact: true });
    const label = tools.getByRole("status");
    await expect(label).toHaveText("Saved");
    const buttons = tools.getByRole("button");
    await expect(buttons.first()).toHaveAccessibleName("Save");
    await expect(buttons.nth(1)).toHaveAccessibleName("Add photos");
    await expect(buttons.last()).toHaveAccessibleName("Reset");
    const icon = save.locator(":scope > svg");
    const check = save.getByTestId("save-confirmation");
    const spinner = save.getByRole("progressbar", { includeHidden: true });
    await expect(check).toHaveCount(0);
    await expect(icon).toHaveCSS("color", "rgb(255, 255, 255)");
    const disk = await icon.innerHTML();
    await expect(save).toHaveCSS("background-color", "rgb(58, 58, 58)");
    await expect(save).toHaveAccessibleDescription("Saved");
    await expect(save.locator("svg")).toHaveCount(1);
    await save.hover();
    await expect(save).toHaveCSS("background-color", "rgb(72, 72, 72)");
    await expect(page.getByRole("tooltip")).toHaveCount(0);
    const bounds = await save.boundingBox();
    await save.click();
    await expect(spinner).toBeVisible();
    await expect(spinner).toHaveCSS("color", "rgb(255, 255, 255)");
    await expect(spinner).toHaveCSS("animation-duration", "2s");
    await expect(save).toHaveAccessibleDescription("Saved");
    await expect(check).toHaveCSS("color", "rgb(255, 255, 255)");
    expect(await icon.innerHTML()).not.toBe(disk);
    await expect(check).toHaveCount(0);
    expect(await icon.innerHTML()).toBe(disk);
    await expect(spinner).toHaveCount(0);

    await page.evaluate(() => {
        window.photobookSaveTest = {
            heldTitles: ["First edit", "Second edit"],
            startedTitles: [],
            failedTitle: "Failed edit",
        };
        const put = Object.getOwnPropertyDescriptor(
            IDBObjectStore.prototype,
            "put",
        )!.value as IDBObjectStore["put"];
        IDBObjectStore.prototype.put = function (
            value: unknown,
            key?: IDBValidKey,
        ) {
            if (this.name !== "metadata" || key !== "bookState")
                return put.call(this, value, key);
            const title = (value as BookState).pages[0]!.coverTitle ?? "";
            const state = window.photobookSaveTest;
            if (title === state.failedTitle)
                throw new DOMException(
                    "Test save failure",
                    "QuotaExceededError",
                );
            const request = put.call(this, value, key);
            state.startedTitles.push(title);
            const keepAlive = () => {
                if (state.heldTitles.includes(title))
                    this.get("bookState").addEventListener(
                        "success",
                        keepAlive,
                    );
            };
            keepAlive();
            return request;
        };
    });

    await editCoverTitle("First edit");
    await expect(label).toHaveText("Saving…");
    await expect(icon).toHaveCount(0);
    await expect(spinner).toBeVisible();
    expect(await save.boundingBox()).toMatchObject({
        width: bounds?.width,
        height: bounds?.height,
    });
    await expect
        .poll(() => page.evaluate(() => window.photobookSaveTest.startedTitles))
        .toContain("First edit");

    await editCoverTitle("Second edit");
    await page.evaluate(() => {
        window.photobookSaveTest.heldTitles = ["Second edit"];
    });
    await expect
        .poll(() => page.evaluate(() => window.photobookSaveTest.startedTitles))
        .toContain("Second edit");
    await expect(label).toHaveText("Saving…");

    await page.evaluate(() => {
        window.photobookSaveTest.heldTitles = [];
    });
    await expect(label).toHaveText("Saved");
    await expect(check).toBeVisible();
    await expect(spinner).toHaveCount(0);
    expect(await save.boundingBox()).toMatchObject({
        width: bounds?.width,
        height: bounds?.height,
    });

    await editCoverTitle("Failed edit");
    await expect(label).toHaveText("Saving…");
    const retry = tools.getByRole("button", { name: "Retry save" });
    await expect(retry).toBeVisible();
    await expect(retry).toHaveText("Retry save");
    await expect(label).toHaveText("Retry save");
    await page.evaluate(() => {
        window.photobookSaveTest.failedTitle = null;
    });
    await retry.click();
    await expect(spinner).toBeVisible();
    await expect(label).toHaveText("Saved");
    await expect(check).toBeVisible();
    await editCoverTitle("Recovered edit");
    await expect(label).toHaveText("Saving…");
    await expect(save).toBeVisible();
    await expect(label).toHaveText("Saved");

    await page.reload();
    await expect(
        cover.getByText("Recovered edit", { exact: true }),
    ).toBeVisible();
    await expect(label).toHaveText("Saved");
    await page.evaluate(() => {
        window.photobookSaveLabels = [];
        window.photobookSpinnerShown = false;
        new MutationObserver(() => {
            const label = document.querySelector(
                'nav[aria-label="Photobook tools"] [role="status"]',
            );
            if (label?.textContent)
                window.photobookSaveLabels.push(label.textContent);
            if (
                document.querySelector(
                    'nav[aria-label="Photobook tools"] [role="progressbar"]',
                )
            )
                window.photobookSpinnerShown = true;
        }).observe(document.body, {
            subtree: true,
            childList: true,
            characterData: true,
        });
    });
    const interiorSpread = page.locator('[data-spread-index="1"]');
    const interior = interiorSpread.locator("[data-book-page]").first();
    const photo = interior.locator('[draggable="true"][tabindex="-1"]');
    const preview = page.getByRole("button", { name: "Preview", exact: true });
    await interior.scrollIntoViewIfNeeded();
    await preview.focus();
    await photo.click();
    await interiorSpread.click({ position: { x: 2, y: 2 } });
    await interior.hover();
    const caption = interior.getByText("Add caption...").first().locator("..");
    await caption.click();
    await photo.click();
    await interiorSpread.click({ position: { x: 2, y: 2 } });
    await caption.click();
    const captionInput = interior.locator("input");
    await expect(captionInput).toBeFocused();
    await preview.focus();
    await expect(preview).toBeFocused();
    await expect(caption).toBeVisible();
    await caption.click();
    await expect(captionInput).toBeFocused();
    await photo.click();
    await page.waitForTimeout(1200);
    await expect(
        page.getByRole("button", { name: "Undo", exact: true }),
    ).toBeDisabled();
    await page.locator('[data-spread-index="6"]').scrollIntoViewIfNeeded();
    await expect
        .poll(() => readSavedBook(page).then((book) => book.currentSpreadIndex))
        .toBeGreaterThan(0);
    await expect(label).toHaveText("Saved");
    await page.getByRole("button", { name: "Preview", exact: true }).click();
    await expect(save).toHaveCount(0);
    await page.getByRole("button", { name: "Edit", exact: true }).click();
    await expect(label).toHaveText("Saved");
    expect(await page.evaluate(() => window.photobookSaveLabels)).not.toContain(
        "Saving…",
    );
    expect(await page.evaluate(() => window.photobookSpinnerShown)).toBe(false);
    await interior.scrollIntoViewIfNeeded();
    await photo.click();
    await page.getByRole("button", { name: "Zoom in", exact: true }).click();
    await expect(label).toHaveText("Saving…");
    await expect(spinner).toBeVisible();
    await expect(label).toHaveText("Saved");
    await expect(check).toBeVisible();
    await interiorSpread.click({ position: { x: 2, y: 2 } });
    await caption.click();
    await page.clock.install();
    await page.clock.pauseAt(new Date(Date.now() + 1000));
    await captionInput.fill("Edited caption");
    await save.click();
    await page.clock.runFor(50);
    await expect
        .poll(async () =>
            (await readSavedBook(page)).pages.flatMap((p) => [
                p.topCaption,
                p.bottomCaption,
            ]),
        )
        .toContain("Edited caption");
    await page.clock.resume();
    await page.reload();
    await interior.scrollIntoViewIfNeeded();
    await expect(interior.getByText("Edited caption")).toBeVisible();
});

async function setSavedEnteCover(
    page: Page,
    fileName: string,
    originalStatus: "pending" | "failed",
) {
    await page.evaluate(
        ({ fileName, originalStatus }) =>
            new Promise<void>((resolve) => {
                const request = indexedDB.open("photobook", 1);
                request.onsuccess = () => {
                    const db = request.result;
                    const tx = db.transaction(
                        ["metadata", "photo_blobs"],
                        "readwrite",
                    );
                    const store = tx.objectStore("metadata");
                    const read = store.get("photos") as IDBRequest<Photo[]>;
                    read.onsuccess = () => {
                        const photos = read.result;
                        photos[0] = {
                            ...photos[0]!,
                            source: "ente",
                            fileName,
                            originalStatus,
                            enteOriginal: {
                                downloadOrigin:
                                    "https://photobook-download.test",
                                accessToken: "test",
                                enteFileId: 1,
                                mediaKind: "image",
                                fileKey: "test",
                                fileDecryptionHeader: "test",
                            },
                        };
                        tx.objectStore("photo_blobs").delete(photos[0].id);
                        store.put(photos, "photos");
                    };
                    tx.oncomplete = () => {
                        db.close();
                        resolve();
                    };
                };
            }),
        { fileName, originalStatus },
    );
}

test("continuing a book skips an unsupported Ente photo once", async ({
    page,
}) => {
    await importTestPhotos(page);
    const status = page.locator(
        'nav[aria-label="Photobook tools"] [role="status"]',
    );
    await expect(status).toHaveText("Saved");
    await setSavedEnteCover(page, "cover.DNG", "failed");
    await page.goto("/");
    const resume = page
        .getByRole("link", { name: "Continue existing photobook" })
        .first();
    await expect(resume).toBeVisible();
    await expect(page.getByRole("dialog")).toHaveCount(0);
    await resume.click();
    const warning = page.getByRole("dialog", { name: "1 photo skipped" });
    await expect(warning.getByRole("listitem")).toHaveText(["cover.DNG"]);
    await warning.getByRole("button", { name: "Got it" }).click();
    await expect(status).toHaveText("Saved");
    await page.reload();
    await expect(status).toHaveText("Saved");
    await expect(page.getByRole("dialog")).toHaveCount(0);
    await expect(
        page.locator(
            '[data-spread-index="0"] [draggable="true"][tabindex="-1"]',
        ),
    ).toHaveCount(0);
    await page.getByRole("tab", { name: "Photos" }).click();
    await expect(page.locator("[data-gallery-photo] img")).toHaveAttribute(
        "alt",
        "interior.png",
    );
});

test("background photo download updates do not show saving", async ({
    page,
}) => {
    await importTestPhotos(page);
    const label = page.locator(
        'nav[aria-label="Photobook tools"] [role="status"]',
    );
    await expect(label).toHaveText("Saved");
    await setSavedEnteCover(page, "cover.png", "pending");
    let finishDownload!: () => void;
    const download = new Promise<void>((resolve) => {
        finishDownload = resolve;
    });
    await page.route("https://photobook-download.test/**", async (route) => {
        await download;
        await route.fulfill({ status: 403, body: "Test download failure" });
    });
    await page.addInitScript(() => {
        window.photobookSaveLabels = [];
        new MutationObserver(() => {
            const label = document.querySelector(
                'nav[aria-label="Photobook tools"] [role="status"]',
            );
            if (label?.textContent)
                window.photobookSaveLabels.push(label.textContent);
        }).observe(document, {
            subtree: true,
            childList: true,
            characterData: true,
        });
    });
    const downloadStarted = page.waitForRequest(
        "https://photobook-download.test/**",
    );
    await page.reload();
    await downloadStarted;
    await expect(label).toHaveText("Saved");
    finishDownload();
    const warning = page.getByRole("dialog", { name: "1 photo can’t be used" });
    await expect(warning.getByRole("listitem")).toHaveText(["cover.png"]);
    await expect
        .poll(() =>
            page.evaluate(
                () =>
                    new Promise<string | undefined>((resolve) => {
                        const request = indexedDB.open("photobook", 1);
                        request.onsuccess = () => {
                            const db = request.result;
                            const read = db
                                .transaction("metadata")
                                .objectStore("metadata")
                                .get("photos") as IDBRequest<Photo[]>;
                            read.onsuccess = () => {
                                db.close();
                                resolve(read.result[0]?.originalStatus);
                            };
                        };
                    }),
            ),
        )
        .toBe("failed");
    await expect(label).toHaveText("Saved");
    expect(await page.evaluate(() => window.photobookSaveLabels)).not.toContain(
        "Saving…",
    );
});

test("removing a failed original from the book can be undone", async ({
    page,
}) => {
    await importTestPhotos(page);
    const status = page.locator(
        'nav[aria-label="Photobook tools"] [role="status"]',
    );
    await expect(status).toHaveText("Saved");
    await setSavedEnteCover(page, "cover.heic", "failed");
    await page.reload();
    const warning = page.getByRole("dialog", { name: "1 photo can’t be used" });
    await expect(
        warning.getByRole("link", { name: "Contact support" }),
    ).toHaveAttribute("href", "mailto:support@ente.com");
    await warning.getByRole("button", { name: "Remove from book" }).click();
    await page.getByRole("tab", { name: "Photos" }).click();
    await expect(page.getByLabel("cover.heic · Unused")).toBeVisible();
    await page.getByRole("button", { name: "Undo" }).click();
    await expect(page.getByLabel("cover.heic · Cover")).toBeVisible();
    await expect(warning).toHaveCount(0);
});

test("the header shows the white photobook wordmark while spine titles are unavailable", async ({
    page,
}) => {
    test.skip(SPINE_TITLE_ENABLED);
    await importTestPhotos(page);
    const wordmark = page
        .locator("header")
        .getByText("photobook", { exact: true });
    const input = page.getByRole("textbox", { name: "Photobook title" });
    await expect(wordmark).toHaveCSS("color", "rgb(255, 255, 255)");
    await expect(input).toHaveCount(0);
    await page.getByRole("button", { name: "Preview", exact: true }).click();
    await expect(wordmark).toBeVisible();
    await expect(input).toHaveCount(0);
    await page.setViewportSize({ width: 390, height: 844 });
    await expect(wordmark).toBeVisible();
    await expect(input).toHaveCount(0);
});

test("checkout waits for a spine title with no emojis", async ({ page }) => {
    test.skip(!SPINE_TITLE_ENABLED);
    await importTestPhotos(page);
    const title = page.getByRole("textbox", { name: "Photobook title" });
    const message = "Emojis are not supported";
    await title.fill("Camp Journal 🏕️");
    await expect(title).toHaveAttribute("aria-invalid", "true");
    await expect(page.getByRole("tooltip")).toHaveText(message);
    await expect(page.getByText(message, { exact: true })).toHaveCSS(
        "background-color",
        "rgb(183, 28, 28)",
    );
    await title.press("Enter");
    await expect(
        page.locator('nav[aria-label="Photobook tools"] [role="status"]'),
    ).toHaveText("Saved");
    await page.reload();
    await expect(title).toHaveValue("Camp Journal 🏕️");
    const orderRequests: string[] = [];
    await page.route(/\/uploads(?:$|[/?])/, (route) => {
        orderRequests.push(route.request().url());
        return route.abort();
    });
    await page.getByRole("button", { name: "Preview", exact: true }).click();
    await page.getByRole("button", { name: "Continue" }).click();
    const alert = page.getByRole("alert").filter({ hasText: message });
    const checkoutMessage = "Emojis are not supported in the spine title";
    await expect(alert).toHaveText(checkoutMessage);
    const visibleMessages = await alert.evaluate(async (element) => {
        const messages = new Set<string>();
        while (element.isConnected) {
            messages.add(element.textContent);
            await new Promise(requestAnimationFrame);
        }
        return [...messages];
    });
    expect(visibleMessages).toEqual([checkoutMessage]);

    await page.setViewportSize({ width: 390, height: 844 });
    const footer = (await page.locator("footer").boundingBox())!;
    await title.fill("Winter trip ❄️");
    await title.press("Enter");
    await expect(alert).toHaveText(checkoutMessage);
    await expect(alert).toHaveCSS("width", "366px");
    expect((await alert.boundingBox())!.y).toBeGreaterThanOrEqual(footer.y);
    expect(orderRequests).toEqual([]);
    await title.fill("Camp Journal");
    await page.getByRole("button", { name: "Continue" }).click();
    await expect(
        page.getByRole("dialog", { name: "Choose a destination" }),
    ).toBeVisible();
});

for (const [pageCount, title] of [
    [22, "Too few pages"],
    [102, "Too many pages"],
    [23, "Check delivery"],
    [100, "Check delivery"],
] as const) {
    test(`Check delivery opens “${title}” for a ${pageCount}-page draft`, async ({
        page,
    }) => {
        await importTestPhotos(page);
        await expect(
            page
                .getByRole("navigation", { name: "Photobook tools" })
                .getByRole("status"),
        ).toHaveText("Saved");
        const book = await readSavedBook(page);
        book.pages = Array.from({ length: pageCount }, makeBlankPage);
        await page.evaluate(
            (draft) =>
                new Promise<void>((resolve, reject) => {
                    const open = indexedDB.open("photobook", 1);
                    open.onerror = () => reject(open.error!);
                    open.onsuccess = () => {
                        const db = open.result;
                        const tx = db.transaction("metadata", "readwrite");
                        tx.objectStore("metadata").put(draft, "bookState");
                        tx.oncomplete = () => resolve();
                        tx.onabort = () => reject(tx.error!);
                        db.close();
                    };
                }),
            book,
        );
        await page.reload();
        await page
            .getByRole("button", { name: "Check delivery", exact: true })
            .click();
        const dialog = page.getByRole("dialog", { name: title, exact: true });
        await expect(dialog).toBeVisible();
        if (title === "Check delivery") {
            await expect(dialog.getByRole("combobox")).toBeVisible();
        } else {
            await expect(page.getByRole("combobox")).toHaveCount(0);
            await dialog
                .getByRole("button", { name: "Back to editing" })
                .click();
            await expect(dialog).toBeHidden();
        }
    });
}

for (const entry of ["editor", "desktop preview", "mobile preview"]) {
    test(`only supported countries request a delivery quote from the ${entry}`, async ({
        page,
    }) => {
        const quotes: unknown[] = [];
        await page.route("**/checkout", (route) => {
            quotes.push(route.request().postDataJSON());
            return route.fulfill({ status: 204 });
        });
        if (entry === "mobile preview")
            await page.setViewportSize({ width: 393, height: 852 });
        await importTestPhotos(page);
        if (entry === "desktop preview")
            await page
                .getByRole("button", { name: "Preview", exact: true })
                .click();
        await page
            .getByRole("button", {
                name: entry === "editor" ? "Check delivery" : "Continue",
                exact: true,
            })
            .click();
        const dialog = page.getByRole("dialog");
        const country = dialog.getByRole("combobox", {
            name: "Country or region",
        });
        const check = dialog.getByRole("button", { name: "Check delivery" });
        await country.fill("India");
        await page.getByRole("option", { name: "India", exact: true }).click();
        await check.click();
        await expect(
            dialog.getByRole("button", { name: "Checking delivery…" }),
        ).toBeDisabled();
        await expect(dialog.getByRole("status")).toHaveText(
            "Shipping is unavailable here.",
        );
        expect(quotes).toEqual([]);

        await country.fill("Canada");
        await page.getByRole("option", { name: "Canada" }).click();
        await check.click();
        await expect(
            dialog.getByRole("button", {
                name: entry === "editor" ? "Continue" : "Checkout",
            }),
        ).toBeEnabled();
        expect(quotes).toEqual([
            { cover: "layflat", pages: 24, destination: { countryCode: "CA" } },
        ]);
    });
}

test("delivery is checked by country again when the book’s page count changes", async ({
    page,
}) => {
    const quotes: unknown[] = [];
    await page.route("**/checkout", (route) => {
        if (route.request().method() !== "POST") return route.fallback();
        quotes.push(route.request().postDataJSON());
        return route.fulfill({ status: quotes.length === 1 ? 204 : 422 });
    });
    await importTestPhotos(page);
    await page
        .getByRole("button", { name: "Check delivery", exact: true })
        .click();
    const check = page.getByRole("dialog", { name: "Check delivery" });
    await check.getByRole("combobox").fill("Canada");
    await page.getByRole("option", { name: "Canada" }).click();
    await check.getByRole("button", { name: "Check delivery" }).click();
    await check.getByRole("button", { name: "Continue" }).click();
    await page.getByRole("button", { name: "Preview", exact: true }).click();
    await expect(page.getByRole("button", { name: "Checkout" })).toBeVisible();
    await page.getByRole("button", { name: "Edit", exact: true }).click();

    await page.getByRole("button", { name: "Add pages", exact: true }).click();
    const add = page.getByRole("dialog", { name: "Add pages" });
    await add.getByRole("combobox", { name: "Number of pages" }).click();
    await page.getByRole("option", { name: "2 pages", exact: true }).click();
    await add.getByRole("button", { name: "Add 2 pages" }).click();
    await page.getByRole("button", { name: "Preview", exact: true }).click();
    await page.getByRole("button", { name: "Continue" }).click();
    const checkout = page.getByRole("dialog", { name: "Choose a destination" });
    await checkout.getByRole("combobox").fill("Canada");
    await page.getByRole("option", { name: "Canada" }).click();
    await checkout.getByRole("button", { name: "Check delivery" }).click();
    await expect(checkout.getByRole("status")).toHaveText(
        "Shipping is unavailable here.",
    );
    expect(quotes).toEqual(
        [24, 26].map((pages) => ({
            cover: "layflat",
            pages,
            destination: { countryCode: "CA" },
        })),
    );
});

test("download and checkout reopen the photo dialog when a retry fails", async ({
    page,
}) => {
    await importTestPhotos(page);
    await expect(
        page.locator('nav[aria-label="Photobook tools"] [role="status"]'),
    ).toHaveText("Saved");
    await setSavedEnteCover(page, "cover.heic", "failed");
    const original = "https://photobook-download.test/**";
    await page.route(original, (route) => route.fulfill({ status: 403 }));
    await page.route("**/checkout", (route) => route.fulfill({ status: 200 }));
    await page.reload();

    const warning = page.getByRole("dialog", { name: "1 photo can’t be used" });
    const close = warning.getByRole("button", { name: "Close" });
    await close.click();
    await page.getByRole("button", { name: "Preview", exact: true }).click();
    const download = page.waitForRequest(original);
    await page
        .getByRole("button", {
            name: "Download the full-resolution print file",
        })
        .click();
    await download;
    await expect(warning.getByRole("listitem")).toHaveText(["cover.heic"]);
    await expect(page.getByText(/try again/i)).toHaveCount(0, {
        timeout: 1000,
    });
    await close.click();

    await page.getByRole("button", { name: "Continue" }).click();
    await page
        .getByRole("combobox", { name: "Country or region" })
        .fill("United States");
    await page.getByRole("option", { name: "United States" }).click();
    await page.getByRole("button", { name: "Check delivery" }).click();
    const checkout = page.waitForRequest(original);
    await page.getByRole("button", { name: "Checkout" }).click();
    await checkout;
    await expect(warning.getByRole("listitem")).toHaveText(["cover.heic"]);
    await expect(page.getByText(/try again/i)).toHaveCount(0, {
        timeout: 1000,
    });
});
