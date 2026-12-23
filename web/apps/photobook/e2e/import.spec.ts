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

test("original download updates do not postpone a pending title save", async ({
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
    const title = page.getByRole("textbox", { name: "Photobook title" });
    await expect(title).toBeVisible();
    await page.clock.pauseAt((await page.evaluate(() => Date.now())) + 1000);
    await title.fill("Summer trip");
    await title.press("Enter");
    await page.clock.runFor(300);
    download.resolve(undefined);
    await expect(
        page.getByRole("dialog", { name: "1 photo can’t be used" }),
    ).toBeVisible();
    await page.clock.runFor(300);
    await expect
        .poll(async () => (await savedBook(page)).book?.title)
        .toBe("Summer trip");
    expect((await savedBook(page)).photos?.[0]?.originalStatus).toBe("failed");
});

test("the delivery check waits for the missing original warning to close", async ({
    page,
}) => {
    const { url } = await photosAlbum(page);
    await page.route(`${albumFileOrigin}/download/**`, (route) =>
        route.fulfill({ status: 503 }),
    );
    await page.clock.install();
    await page.goto(url);
    const warning = page.getByRole("dialog", { name: "1 photo can’t be used" });
    const delivery = page.getByRole("dialog", { name: "Check delivery" });
    await expect(warning).toBeVisible();
    await page.clock.fastForward(9000);
    await expect(delivery).toHaveCount(0);
    await warning.getByRole("button", { name: "Close" }).click();
    await expect(warning).toBeHidden();
    await page.clock.fastForward(9000);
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
