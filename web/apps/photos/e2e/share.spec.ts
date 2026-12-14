import type { Page } from "@playwright/test";
import { createAccount, signUp } from "../../../e2e/fixtures/account";
import { expect, test } from "../../../e2e/fixtures/test";
import { logout, signIn } from "./account";

const photoWidth = 1600;

const expectPhotoInTrip = async (page: Page) => {
    await page.getByRole("button", { name: "Albums", exact: true }).click();
    await page
        .getByRole("navigation", { name: "Albums", exact: true })
        .getByRole("button", { name: "Trip", exact: true })
        .click();
    await expect(page.getByText("1 memory", { exact: true })).toBeVisible();
    await page
        .locator('.photo-list input[type="checkbox"] + img')
        .locator("..")
        .click();
    const viewer = page.getByRole("dialog").and(page.locator(".pswp"));
    await expect(
        viewer.locator(
            '[aria-hidden="false"] img.pswp__img:not(.pswp__img--placeholder)',
        ),
    ).toHaveJSProperty("naturalWidth", photoWidth);
};

test("shares an album with a PQ copy of its key and keeps it across sign-ins", async ({
    page,
    browser,
    baseURL,
}) => {
    const owner = createAccount();
    const sharee = createAccount();
    const shareePage = await browser.newPage({ baseURL });
    await signUp(shareePage, sharee);
    await shareePage
        .getByRole("button", { name: "Continue with 10 GB plan" })
        .click();

    await signUp(page, owner);
    await page
        .getByRole("button", { name: "Continue with 10 GB plan" })
        .click();
    await page.getByRole("button", { name: "Albums", exact: true }).click();
    const albums = page.getByRole("navigation", {
        name: "Albums",
        exact: true,
    });
    await albums.getByRole("button", { name: "New album" }).click();
    const newAlbum = page.getByRole("dialog", { name: "New album" });
    await newAlbum.getByRole("textbox", { name: "Album name" }).fill("Trip");
    await newAlbum.getByRole("button", { name: "Create", exact: true }).click();
    await expect(newAlbum).toBeHidden();

    const image = await page.evaluate((width) => {
        const canvas = document.createElement("canvas");
        canvas.width = width;
        canvas.height = 900;
        canvas.getContext("2d")!.fillRect(0, 0, width, canvas.height);
        return canvas.toDataURL().split(",")[1]!;
    }, photoWidth);
    await page.getByRole("button", { name: "Upload", exact: true }).click();
    const chooser = page.waitForEvent("filechooser");
    await page.getByRole("button", { name: "Files", exact: true }).click();
    await (
        await chooser
    ).setFiles({
        name: "trip.png",
        mimeType: "image/png",
        buffer: Buffer.from(image, "base64"),
    });
    await page
        .getByRole("dialog")
        .filter({ has: page.getByText("Upload to album", { exact: true }) })
        .getByRole("button", { name: /^Trip\b/ })
        .click();
    await albums.getByRole("button", { name: "Trip", exact: true }).click();
    await expect(page.getByText("1 memory", { exact: true })).toBeVisible();

    await page.getByRole("button", { name: "Share album" }).click();
    await page.getByRole("button", { name: "Add viewers" }).click();
    const share = page.waitForRequest(
        (request) => new URL(request.url()).pathname === "/collections/share",
    );
    const email = page.getByRole("textbox", { name: "Enter email address" });
    await email.fill(sharee.email);
    await email.press("Enter");
    const sent = (await share).postDataJSON() as Record<string, unknown>;
    expect(sent.pqEncryptedKey).toBeTruthy();
    await expect(
        page.getByText("Shared with 1 person", { exact: true }),
    ).toBeVisible();

    const pulled = shareePage.waitForResponse(
        (response) => new URL(response.url()).pathname === "/collections/v2",
        { timeout: 0 },
    );
    await shareePage.reload();
    const { collections } = (await (await pulled).json()) as {
        collections: Record<string, unknown>[];
    };
    const received = collections.find(({ id }) => id === sent.collectionID);
    expect(received?.pqEncryptedKey).toBeTruthy();
    expect(received?.encryptedKey).toBeUndefined();
    await expectPhotoInTrip(shareePage);
    await shareePage.goto("/gallery");
    await logout(shareePage);
    await signIn(shareePage, sharee);
    await expectPhotoInTrip(shareePage);

    await page.goto("/gallery");
    await logout(page);
    await signIn(page, owner);
    await expectPhotoInTrip(page);
});
