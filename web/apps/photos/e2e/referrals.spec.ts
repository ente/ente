import type { Page } from "@playwright/test";
import { createAccount, signUp } from "../../../e2e/fixtures/account";
import { expect, test } from "../../../e2e/fixtures/test";

const openReferrals = async (page: Page) => {
    await page.getByRole("button", { name: "Settings", exact: true }).click();
    await page.getByText("Referrals", { exact: true }).click();
};

test("changes and claims a referral and shows the server cap", async ({
    signedInPage: inviter,
    browser,
    baseURL,
}) => {
    await inviter
        .getByRole("button", { name: "Continue with 10 GB plan" })
        .click();
    await openReferrals(inviter);
    await inviter.getByRole("button", { name: "Change your code" }).click();
    const change = inviter.getByRole("dialog", { name: "Change your code" });
    await change.getByRole("textbox").fill("gruß42");
    const request = inviter.waitForRequest("**/storage-bonus/change-code");
    await change.getByRole("button", { name: "Save" }).click();
    expect((await request).postDataJSON()).toEqual({ code: "GRUSS42" });
    await expect(inviter.getByText("GRUSS42", { exact: true })).toBeVisible();

    const invitee = await browser.newPage({ baseURL });
    try {
        await signUp(invitee, createAccount());
        await invitee
            .getByRole("button", { name: "Continue with 10 GB plan" })
            .click();
        await openReferrals(invitee);
        await invitee.getByRole("button", { name: "Apply code" }).click();
        const claim = invitee.getByRole("dialog", { name: "Apply code" });
        await claim.getByRole("textbox").fill("notarealcode");
        await claim.getByRole("button", { name: "Apply code" }).click();
        await expect(claim.getByText("Invalid code")).toBeVisible();
        await claim.getByRole("textbox").fill(" gruss42 ");
        await claim.getByRole("button", { name: "Apply code" }).click();
        await expect(invitee.getByText("10 GB claimed!")).toBeVisible();
        await invitee.getByRole("button", { name: "Details" }).click();
        await expect(invitee.getByLabel("Earned: 10 GB")).toBeVisible();
        await expect(invitee.getByLabel("Usable: 10 GB")).toBeVisible();
    } finally {
        await invitee.close();
    }
});

for (const cap of [undefined, 0]) {
    test(`renders usable storage when the server cap is ${cap}`, async ({
        page,
    }) => {
        await page.route("**/users/details/v2*", async (route) => {
            const response = await route.fetch();
            const body = (await response.json()) as Record<string, unknown>;
            await route.fulfill({
                response,
                json: { ...body, referralStorageCap: cap },
            });
        });
        await signUp(page, createAccount());
        await page
            .getByRole("button", { name: "Continue with 10 GB plan" })
            .click();
        await openReferrals(page);
        await page.getByRole("button", { name: "Details" }).click();
        await expect(page.getByLabel("Earned: 0 GB")).toBeVisible();
        if (cap === undefined) {
            await expect(page.getByText("Usable", { exact: true })).toHaveCount(
                0,
            );
        } else {
            await expect(page.getByLabel("Usable: 0 GB")).toBeVisible();
        }
    });
}
