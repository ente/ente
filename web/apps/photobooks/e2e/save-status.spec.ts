import { expect, test, type Page } from "@playwright/test";
import type { Photo } from "../src/lib/types";

declare global {
    interface Window {
        photobookSaveLabels: string[];
        photobookSaveTransitions: { label: string; time: number }[];
        photobookSpinnerAppearances: number;
        photobookFocusEvents: string[];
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
        window.photobookFocusEvents = [];
        for (const event of ["focus", "blur"])
            window.addEventListener(event, () =>
                window.photobookFocusEvents.push(event),
            );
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
    const session = await page.context().newCDPSession(page);
    await session.send("Emulation.setFocusEmulationEnabled", {
        enabled: false,
    });
    const otherTab = await page.context().newPage();
    await otherTab.bringToFront();
    await page.bringToFront();
    await otherTab.close();
    await expect
        .poll(() => page.evaluate(() => window.photobookFocusEvents))
        .toEqual(expect.arrayContaining(["blur", "focus"]));
    await session.detach();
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
    await interior.locator("input").fill("Edited caption");
    await interior.locator("input").press("Enter");
    await expect(label).toHaveText("Saving…");
    await expect(label).toHaveText("Saved in this browser");
    await page.reload();
    await interior.scrollIntoViewIfNeeded();
    await expect(interior.getByText("Edited caption")).toBeVisible();
});

test("background photo download updates do not show saving", async ({
    page,
}) => {
    await importTestPhotos(page);
    const label = page.locator(
        'header [role="status"] > span[aria-hidden="false"] > span:last-child',
    );
    await expect(label).toHaveText("Saved in this browser");
    await page.evaluate(
        () =>
            new Promise<void>((resolve) => {
                const request = indexedDB.open("photobook", 1);
                request.onsuccess = () => {
                    const db = request.result;
                    const tx = db.transaction("metadata", "readwrite");
                    const store = tx.objectStore("metadata");
                    const read = store.get("photos") as IDBRequest<Photo[]>;
                    read.onsuccess = () => {
                        const photos = read.result;
                        photos[0] = {
                            ...photos[0]!,
                            source: "ente",
                            originalStatus: "pending",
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
                        store.put(photos, "photos");
                    };
                    tx.oncomplete = () => {
                        db.close();
                        resolve();
                    };
                };
            }),
    );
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
