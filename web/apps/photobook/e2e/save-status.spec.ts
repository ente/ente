import { expect, test, type Page } from "@playwright/test";
import type { Photo } from "../src/lib/types";

declare global {
    interface Window {
        photobookSaveLabels: string[];
        photobookSaveTransitions: { label: string; time: number }[];
        photobookSpinnerAppearances: number;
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

test("save status waits for the latest draft and never confirms a failed write", async ({
    page,
}) => {
    await importTestPhotos(page);
    const status = page.locator('header [role="status"]');
    const label = status.locator('span[aria-hidden="false"] > span:last-child');
    await expect(label).toHaveText("Saved in this browser");
    const bounds = await status.boundingBox();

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
            const { title } = value as { title: string };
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

    const title = page.getByRole("textbox", { name: "Photobook title" });
    await title.fill("First edit");
    await title.press("Enter");
    await expect(label).toHaveText("Saving…");
    await expect(status.locator("svg").first()).toBeHidden();
    await expect(status.locator(".MuiCircularProgress-root")).toBeVisible();
    expect(await status.boundingBox()).toMatchObject({
        width: bounds?.width,
        height: bounds?.height,
    });
    await expect
        .poll(() => page.evaluate(() => window.photobookSaveTest.startedTitles))
        .toContain("First edit");

    await title.fill("Second edit");
    await title.press("Enter");
    await page.evaluate(() => {
        window.photobookSaveTest.heldTitles = ["Second edit"];
    });
    await expect
        .poll(() => page.evaluate(() => window.photobookSaveTest.startedTitles))
        .toContain("Second edit");
    await expect(label).toHaveText("Saving…");
    await expect(status.locator("svg").first()).toBeHidden();
    await expect(status.locator(".MuiCircularProgress-root")).toBeVisible();

    await page.evaluate(() => {
        window.photobookSaveTest.heldTitles = [];
    });
    await expect(label).toHaveText("Saved in this browser");
    await expect(status.locator("svg").first()).toBeVisible();
    expect(await status.boundingBox()).toMatchObject({
        width: bounds?.width,
        height: bounds?.height,
    });

    await title.fill("Failed edit");
    await title.press("Enter");
    await expect(label).toHaveText("Saving…");
    await expect(status).toBeHidden();
    await title.fill("Recovered edit");
    await title.press("Enter");
    await expect(label).toHaveText("Saving…");
    await expect(status).toBeVisible();
    await expect(label).toHaveText("Saved in this browser");

    await page.reload();
    await expect(title).toHaveValue("Recovered edit");
    await expect(label).toHaveText("Saved in this browser");
    await page.evaluate(() => {
        window.photobookSaveLabels = [];
        window.photobookSaveTransitions = [];
        window.photobookSpinnerAppearances = 0;
        new MutationObserver(() => {
            const label = document.querySelector(
                'header [role="status"] > span[aria-hidden="false"] > span:last-child',
            );
            if (label?.textContent)
                window.photobookSaveLabels.push(label.textContent);
            if (
                label?.textContent &&
                window.photobookSaveTransitions.at(-1)?.label !==
                    label.textContent
            )
                window.photobookSaveTransitions.push({
                    label: label.textContent,
                    time: performance.now(),
                });
            if (
                document.querySelector(
                    'header [role="status"] .MuiCircularProgress-root',
                )
            )
                window.photobookSpinnerAppearances++;
        }).observe(document.body, {
            subtree: true,
            childList: true,
            characterData: true,
            attributes: true,
            attributeFilter: ["aria-hidden"],
        });
    });
    const interiorSpread = page.locator('[data-spread-index="1"]');
    const interior = interiorSpread.locator("[data-book-page]").first();
    const photo = interior.locator('[draggable="true"][tabindex="-1"]');
    await interior.scrollIntoViewIfNeeded();
    await title.focus();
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
    await title.focus();
    await expect(title).toBeFocused();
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
        .poll(() =>
            page.evaluate(
                () =>
                    new Promise<number>((resolve) => {
                        const request = indexedDB.open("photobook", 1);
                        request.onsuccess = () => {
                            const db = request.result;
                            const tx = db.transaction("metadata");
                            const read = tx
                                .objectStore("metadata")
                                .get("bookState");
                            tx.oncomplete = () => {
                                db.close();
                                resolve(
                                    (
                                        read.result as {
                                            currentSpreadIndex: number;
                                        }
                                    ).currentSpreadIndex,
                                );
                            };
                        };
                    }),
            ),
        )
        .toBeGreaterThan(0);
    await expect(label).toHaveText("Saved in this browser");
    await page.getByRole("button", { name: "Preview", exact: true }).click();
    await expect(status).toHaveCount(0);
    await page.getByRole("button", { name: "Edit", exact: true }).click();
    await expect(label).toHaveText("Saved in this browser");
    expect(await page.evaluate(() => window.photobookSaveLabels)).not.toContain(
        "Saving…",
    );
    expect(await page.evaluate(() => window.photobookSpinnerAppearances)).toBe(
        0,
    );
    await expect(status.locator(".MuiCircularProgress-root")).toHaveCount(0);
    await interior.scrollIntoViewIfNeeded();
    await photo.click();
    await page.getByRole("button", { name: "Zoom in", exact: true }).click();
    await expect(label).toHaveText("Saving…");
    await expect(label).toHaveText("Saved in this browser");
    const transitions = await page.evaluate(
        () => window.photobookSaveTransitions,
    );
    const saving = transitions.find((state) => state.label === "Saving…")!;
    const saved = transitions.at(-1)!;
    expect(saved.label).toBe("Saved in this browser");
    expect(saved.time - saving.time).toBeGreaterThanOrEqual(950);
    await interiorSpread.click({ position: { x: 2, y: 2 } });
    await caption.click();
    await captionInput.fill("Edited caption");
    await title.focus();
    await expect(label).toHaveText("Saving…");
    await expect(label).toHaveText("Saved in this browser");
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
        'header [role="status"] > span[aria-hidden="false"]',
    );
    await expect(status).toHaveText("Saved in this browser");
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
    await expect(status).toHaveText("Saved in this browser");
    await page.reload();
    await expect(status).toHaveText("Saved in this browser");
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
        'header [role="status"] > span[aria-hidden="false"] > span:last-child',
    );
    await expect(label).toHaveText("Saved in this browser");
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
                'header [role="status"] > span[aria-hidden="false"] > span:last-child',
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
    await expect(label).toHaveText("Saved in this browser");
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
    await expect(label).toHaveText("Saved in this browser");
    expect(await page.evaluate(() => window.photobookSaveLabels)).not.toContain(
        "Saving…",
    );
});

test("removing a failed original from the book can be undone", async ({
    page,
}) => {
    await importTestPhotos(page);
    const status = page.locator(
        'header [role="status"] > span[aria-hidden="false"]',
    );
    await expect(status).toHaveText("Saved in this browser");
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

test("checkout waits for a spine title with no emojis", async ({ page }) => {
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
        page.locator('header [role="status"] > span[aria-hidden="false"]'),
    ).toHaveText("Saved in this browser");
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
    await title.click();
    const dialog = page.getByRole("dialog", { name: "Add a spine title" });
    await expect(dialog.getByText(message, { exact: true })).toHaveCSS(
        "background-color",
        "rgb(183, 28, 28)",
    );
    await expect(dialog.getByRole("button", { name: "Save" })).toBeDisabled();
    expect(orderRequests).toEqual([]);
    await dialog.getByRole("textbox").fill("Camp Journal");
    await dialog.getByRole("button", { name: "Save" }).click();
    await expect(title).toHaveValue("Camp Journal");
    await page.getByRole("button", { name: "Continue" }).click();
    await expect(
        page.getByRole("dialog", { name: "Choose a destination" }),
    ).toBeVisible();
});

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
        /can’t ship this book/,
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
        page.locator('header [role="status"] > span[aria-hidden="false"]'),
    ).toHaveText("Saved in this browser");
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
