import { expect, test, type Page } from "@playwright/test";
import {
    encryptBlobBytes,
    encryptBox,
    encryptMetadataJSON,
    generateKey,
    toB64,
} from "ente-base/crypto/libsodium";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

async function openShare(
    page: Page,
    details: Record<string, unknown>,
    count: number,
    unavailable: number[] = [],
) {
    const secret = "MemoriesTest";
    const key = createHash("sha256").update(secret).digest();
    const box = await encryptBox(Buffer.from(JSON.stringify(details)), key);
    const image = await readFile(
        resolve("apps/memories/public/images/favicon.png"),
    );
    const fileKey = await generateKey();
    const wrapped = await encryptBox(fileKey, key);
    const payload = await encryptBlobBytes(image, fileKey);
    const attributes = {
        decryptionHeader: await toB64(payload.decryptionHeader),
    };
    const keys = {
        encryptedKey: wrapped.encryptedData,
        keyDecryptionNonce: wrapped.nonce,
    };
    const files = await Promise.all(
        Array.from({ length: count }, async (_, position) => {
            const creationTime =
                Date.UTC(2025, Math.floor((position * 12) / count), 5, 12) *
                1000;
            const metadata = await encryptMetadataJSON(
                {
                    fileType: 0,
                    title: "test.png",
                    creationTime,
                    modificationTime: creationTime,
                },
                fileKey,
            );
            return {
                position,
                ...keys,
                file: {
                    ...keys,
                    id: position + 1,
                    collectionID: 1,
                    ownerID: 1,
                    updationTime: creationTime,
                    metadata,
                    file: attributes,
                    thumbnail: attributes,
                },
            };
        }),
    );
    await page.route("**/public-memory/**", async (route) => {
        const path = new URL(route.request().url()).pathname;
        if (path.endsWith("/info"))
            return route.fulfill({
                json: {
                    memoryShare: {
                        id: 1,
                        ...keys,
                        metadataCipher: box.encryptedData,
                        metadataNonce: box.nonce,
                    },
                },
            });
        if (path.endsWith("/files"))
            return route.fulfill({ json: { files: files.toReversed() } });
        if (path.includes("/v3/")) return route.fulfill({ status: 404 });
        if (unavailable.includes(Number(path.split("/").at(-1))))
            return route.fulfill({ body: Buffer.from("corrupt") });
        return route.fulfill({ body: Buffer.from(payload.encryptedData) });
    });
    await page.goto("/sample#" + secret);
}

const comparison = {
    name: "Then & now",
    format: "thenAndNow",
    thenYear: 2020,
    nowYear: 2025,
    yearsApart: 5,
};
const flash = { name: "2025 in a flash", format: "yearInAFlash", year: 2025 };

test("comparison supports dragging, tapping and arrow keys", async ({
    page,
}) => {
    await openShare(page, comparison, 2);
    const slider = page.getByRole("slider", { name: "Compare then and now" });
    await expect(slider.locator("img")).toHaveCount(2);
    await expect(slider).toHaveAttribute("aria-valuenow", "50");
    const rect = (await slider.boundingBox())!;
    await page.mouse.move(rect.x + rect.width / 2, rect.y + 40);
    await page.mouse.down();
    const divider = slider.getByTestId("comparison-divider");
    for (const fraction of [0.8, 0.2, 0.75]) {
        const x = rect.x + rect.width * fraction;
        await page.mouse.move(x, rect.y + 40);
        const line = (await divider.boundingBox())!;
        expect(Math.abs(line.x + line.width / 2 - x)).toBeLessThan(1.5);
    }
    await page.mouse.up();
    await expect(slider).toHaveAttribute("aria-valuenow", "75");
    await slider.click({ position: { x: 10, y: 40 } });
    await expect(slider).toHaveAttribute("aria-valuenow", "100");
    await expect(divider).toHaveCSS("opacity", "0");
    await slider.press("Home");
    await expect(divider).toHaveCSS("opacity", "0");
    await slider.press("End");
    await slider.press("ArrowLeft");
    await expect(slider).toHaveAttribute("aria-valuenow", "95");
    await expect(divider).toHaveCSS("opacity", "1");
});

test("year viewer seeks, pauses and keeps a bounded window", async ({
    page,
}) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await openShare(page, flash, 100);
    const slider = page.getByRole("slider", { name: "Seek through photos" });
    await page.getByRole("button", { name: "Pause playback" }).click();
    await slider.press("Home");
    const bounds = (await slider.boundingBox())!;
    await slider.click({
        position: { x: bounds.width * 0.75, y: bounds.height / 2 },
    });
    await expect(slider).toHaveAttribute("aria-valuenow", "3");
    await page.mouse.move(
        bounds.x + bounds.width / 2,
        bounds.y + bounds.height / 2,
    );
    await page.mouse.down();
    await page.mouse.move(
        bounds.x + bounds.width / 2 - 2 * 84,
        bounds.y + bounds.height / 2,
    );
    await page.mouse.up();
    await expect(slider).toHaveAttribute("aria-valuenow", "5");
    await slider.press("End");
    await expect(slider).toHaveAttribute("aria-valuenow", "100");
    await expect(page.getByText("December", { exact: true })).toBeVisible();
    await slider.press("Home");
    await expect(page.getByText("January", { exact: true })).toBeVisible();
    await page.getByRole("button", { name: "Resume playback" }).click();
    await expect(slider).not.toHaveAttribute("aria-valuenow", "1");
    expect(await page.locator("img").count()).toBeLessThanOrEqual(30);
});

test("one photo finishes and can replay", async ({ page }) => {
    await openShare(page, flash, 1);
    await page.getByRole("button", { name: "Restart memories" }).click();
    await expect(
        page.getByRole("button", { name: "Pause playback" }),
    ).toBeVisible();
});

for (const [name, metadata] of Object.entries({
    legacy: { name: "Legacy" },
    incomplete: comparison,
    malformed: { ...flash, year: "invalid" },
})) {
    test(name + " uses the standard viewer", async ({ page }) => {
        await openShare(page, metadata, 1);
        await expect(page.getByText(metadata.name)).toBeVisible();
        await expect(page.getByRole("slider")).toHaveCount(0);
    });
}

test("lane takes precedence over special details", async ({ page }) => {
    await openShare(
        page,
        {
            ...comparison,
            kind: "lane",
            name: "Memory lane",
            frames: [{ fileID: 1 }, { fileID: 2 }],
        },
        2,
    );
    await expect(
        page.getByRole("heading", { name: /memory lane/i }),
    ).toBeVisible();
});
test("skips a missing photo and advances to the next month with photos", async ({
    page,
}) => {
    await openShare(page, flash, 2, [1]);
    await expect(page.getByText("July", { exact: true })).toBeVisible();
    await expect(page.getByRole("slider")).toHaveAttribute(
        "aria-valuenow",
        "2",
    );
});
test("stepping back skips a missing photo", async ({ page }) => {
    await openShare(page, flash, 3, [2]);
    await page.getByRole("button", { name: "Pause playback" }).click();
    const slider = page.getByRole("slider");
    await slider.press("End");
    await expect(slider).toHaveAttribute("aria-valuenow", "3");
    await slider.press("ArrowLeft");
    await expect(slider).toHaveAttribute("aria-valuenow", "1");
});
test("unavailable comparison shows a retry action", async ({ page }) => {
    await openShare(page, comparison, 2, [1]);
    await expect(
        page.getByRole("button", { name: "Retry loading photos" }),
    ).toBeVisible();
});

test("fast scrubbing follows reversals and resumes playback on release", async ({
    page,
}) => {
    await openShare(page, flash, 24);
    const slider = page.getByRole("slider");
    const bounds = (await slider.boundingBox())!;
    const x = bounds.x + bounds.width / 2;
    const y = bounds.y + bounds.height / 2;
    await page.mouse.move(x, y);
    await page.mouse.down();
    for (const offset of [3, -3, 2, -2, 3, -3]) {
        await page.mouse.move(x + (offset * bounds.width) / 8, y);
    }
    await page.mouse.move(x, y);
    const selected = await slider.getAttribute("aria-valuenow");
    await page.mouse.up();
    await expect(
        page.getByRole("button", { name: "Pause playback" }),
    ).toBeVisible();
    await expect(slider).toHaveAttribute("aria-valuenow", selected!);
    await page.mouse.move(x + 100, y);
    await expect(slider).toHaveAttribute("aria-valuenow", selected!);
    await expect(slider).not.toHaveAttribute("aria-valuenow", selected!);
});

test("the mobile reel keeps portrait thumbnails and clears the photo and header", async ({
    page,
}) => {
    await openShare(page, flash, 24);
    await page.getByRole("button", { name: "Pause playback" }).click();
    const reel = page.getByRole("slider");
    await reel.press("Home");
    for (const [width, height] of [
        [430, 932],
        [390, 844],
        [320, 568],
        [480, 320],
        [568, 320],
        [844, 390],
        [768, 1024],
    ] as const) {
        await page.setViewportSize({ width, height });
        await page.evaluate(
            () =>
                new Promise<void>((resolve) =>
                    requestAnimationFrame(() =>
                        requestAnimationFrame(() => resolve()),
                    ),
                ),
        );
        const current = reel.locator('[aria-current="true"]');
        await expect
            .poll(async () => {
                const card = await current.boundingBox();
                return card ? card.width / card.height : 0;
            })
            .toBeCloseTo(0.8, 1);
        const card = (await current.boundingBox())!;
        expect(card.width).toBeLessThanOrEqual(70);
        const rect = (await reel.boundingBox())!;
        expect(rect.height).toBeGreaterThanOrEqual(44);
        expect(card.y).toBeGreaterThanOrEqual(rect.y);
        expect(card.y + card.height).toBeLessThanOrEqual(rect.y + rect.height);
        const title = (await page.getByRole("heading").boundingBox())!;
        const join = (await page
            .getByRole("link", { name: "Join Ente" })
            .boundingBox())!;
        expect(
            title.y + title.height <= join.y || title.x + title.width <= join.x,
        ).toBeTruthy();
    }
});
