import { expect, test, type Page } from "@playwright/test";
import type { BookState, Photo } from "../src/lib/types";

const png =
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jp1sAAAAASUVORK5CYII=";

const savedBook = (page: Page) =>
    page.evaluate(
        () =>
            new Promise<{ book?: BookState; photos?: Photo[] }>(
                (resolve, reject) => {
                    const open = indexedDB.open("photobook", 1);
                    open.onerror = () =>
                        reject(
                            new Error("Unable to open photobook database", {
                                cause: open.error,
                            }),
                        );
                    open.onsuccess = () => {
                        const db = open.result;
                        const tx = db.transaction("metadata");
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
                },
            ),
    );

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
