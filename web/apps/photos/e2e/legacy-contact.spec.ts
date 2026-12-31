import type { Page } from "@playwright/test";
import type { LegacyInfo } from "ente-contacts/legacy/types";
import { createAccount, signUp } from "../../../e2e/fixtures/account";
import { expect, test } from "../../../e2e/fixtures/test";

const openLegacy = async (page: Page, password: string) => {
    await page.getByRole("button", { name: "Settings", exact: true }).click();
    await page.getByText("Legacy", { exact: true }).click();
    await page
        .getByRole("dialog", { name: "Password" })
        .getByLabel("Password", { exact: true })
        .fill(password);
    await page
        .getByRole("button", { name: "Authenticate", exact: true })
        .click();
};

test("warns before inviting a trusted contact and recovers the owner's account", async ({
    page,
    browser,
    baseURL,
}) => {
    const owner = createAccount();
    const contact = createAccount();
    const contactPage = await browser.newPage({ baseURL });
    try {
        for (const [client, account] of [
            [page, owner],
            [contactPage, contact],
        ] as const) {
            await signUp(client, account);
            await client
                .getByRole("button", { name: "Continue with 10 GB plan" })
                .click();
        }
        let keyLookups = 0;
        let invitations = 0;
        page.on("request", (request) => {
            const url = new URL(request.url());
            if (
                request.method() === "POST" &&
                url.pathname === "/emergency-contacts/add"
            )
                invitations++;
            if (
                request.method() === "GET" &&
                url.pathname === "/users/public-key" &&
                url.searchParams.get("email") === contact.email
            )
                keyLookups++;
        });

        await openLegacy(page, owner.password);
        await expect(page.getByText(/^No legacy accounts yet/)).toBeVisible();
        const illustration = page.locator(
            'img[src="/images/empty-state/legacy.png"]',
        );
        await expect(illustration).toBeVisible();
        const add = page.getByRole("button", {
            name: "Add trusted contact",
            exact: true,
        });
        await add.click();
        const email = page.getByPlaceholder("Enter email");
        const fixtureEmail = "verification@example.com";
        await page.route(
            (url) =>
                url.pathname === "/users/public-key" &&
                url.searchParams.get("email") === fixtureEmail,
            (route) =>
                route.fulfill({
                    json: {
                        publicKey:
                            "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=",
                        pqPublicKey: Buffer.alloc(1216, 2).toString("base64"),
                    },
                }),
        );
        await email.fill(fixtureEmail);
        for (const days of [7, 30, 14]) {
            const choice = page.getByRole("button", {
                name: `${days} days`,
                exact: true,
            });
            await choice.click();
            await expect(choice).toHaveAttribute("aria-pressed", "true");
        }
        await add.click();
        const verification = page.getByRole("dialog", {
            name: "Verification ID",
        });
        const confirmation = page.getByRole("dialog", { name: "Warning" });
        const instructions = verification.getByText("long-press their email");
        await expect(instructions).toBeVisible();
        const words = verification.getByText(/^([a-z]+ ){23}[a-z]+$/);
        await expect(words).toHaveText(
            "clump spring put frozen dinner wonder tragic earn bottom surge demand giggle today frame move olive later wine nominee idea mass secret dice drip",
        );
        await verification.getByRole("button", { name: "Cancel" }).click();
        await expect(email).toHaveValue(fixtureEmail);
        await email.fill(contact.email);
        await add.click();
        await expect(words).toBeVisible();
        const id = await words.innerText();
        const continueButton = verification.getByRole("button", {
            name: "Continue",
        });
        await continueButton.click();
        await expect(confirmation).toContainText(contact.email);
        await expect(confirmation).toContainText("14 days");
        await expect(confirmation).toContainText(
            "block their recovery request",
        );
        await expect(
            confirmation.getByRole("button", { name: "Cancel" }),
        ).toHaveCount(0);
        await confirmation.getByRole("button", { name: "Close" }).click();
        await expect(confirmation).toBeHidden();
        await add.click();
        await expect(words).toHaveText(id);
        await continueButton.click();
        await page.route(
            "**/emergency-contacts/info",
            (route) => route.fulfill({ status: 500, body: "Refresh failed" }),
            { times: 1 },
        );
        await expect(confirmation).toBeVisible();
        expect(invitations).toBe(0);
        const added = page.waitForResponse(
            (response) =>
                response.url().endsWith("/emergency-contacts/add") &&
                response.request().method() === "POST",
        );
        await confirmation.getByRole("button", { name: "Proceed" }).click();
        const invitation = await added;
        expect(invitation.ok()).toBe(true);
        expect(invitations).toBe(1);
        expect(keyLookups).toBe(1);
        const retry = page.getByRole("button", { name: "Retry", exact: true });
        await expect(retry).toBeVisible();
        await expect(add).toBeHidden();
        await retry.click();

        await expect(
            page
                .getByRole("button", { name: contact.email })
                .filter({ hasText: "Invitation pending" }),
        ).toBeVisible();
        await expect(illustration).toHaveCount(0);
        await openLegacy(contactPage, contact.password);
        const ownerRow = contactPage.getByRole("button", { name: owner.email });
        await expect(ownerRow).toBeVisible();
        await expect(
            contactPage.getByText(/^No legacy accounts yet/),
        ).toHaveCount(0);
        await ownerRow.click();
        const accepted = contactPage.waitForResponse(
            "**/emergency-contacts/info",
        );
        await contactPage
            .getByRole("button", { name: "Accept invite" })
            .click();
        await accepted;
        await ownerRow.click();
        const startRecovery = async () => {
            await contactPage
                .getByRole("button", { name: "Start recovery" })
                .click();
            const recoveryInfo = contactPage.waitForResponse(
                "**/emergency-contacts/info",
            );
            await contactPage
                .getByRole("dialog", { name: "Start recovery" })
                .getByRole("button", { name: "Start recovery" })
                .click();
            const info = (await (await recoveryInfo).json()) as LegacyInfo;
            const session = info.othersRecoverySession.find(
                (s) => s.status === "WAITING",
            );
            if (!session)
                throw new Error("Expected a waiting recovery session");
            await expect(
                contactPage.getByRole("button", { name: "Cancel recovery" }),
            ).toBeVisible();
            await expect(
                contactPage.getByRole("button", { name: "Recover account" }),
            ).toHaveCount(0);
            return session;
        };

        const cancelRecovery = async () => {
            await contactPage
                .getByRole("button", { name: "Cancel recovery" })
                .click();
            await contactPage
                .getByRole("dialog", { name: "Cancel recovery" })
                .getByRole("button", { name: "Cancel recovery" })
                .click();
        };

        await startRecovery();
        await cancelRecovery();

        await page.reload();
        await openLegacy(page, owner.password);
        await page.getByRole("button", { name: contact.email }).click();
        await page.getByRole("button", { name: "7 days", exact: true }).click();
        await startRecovery();
        await page.getByRole("button", { name: "Save", exact: true }).click();
        await page
            .getByRole("dialog", { name: "Recovery in progress" })
            .getByRole("button", { name: "Close" })
            .click();
        const warning = page
            .getByRole("alert")
            .filter({ hasText: contact.email });
        await expect(warning).toBeVisible();
        await page.getByRole("button", { name: "Reject recovery" }).click();
        await page
            .getByRole("dialog", { name: "Reject recovery" })
            .getByRole("button", { name: "Reject recovery" })
            .click();
        await expect(warning).toBeHidden();

        const stopped = contactPage.waitForResponse(
            "**/emergency-contacts/stop-recovery",
        );
        await cancelRecovery();
        expect((await stopped).status()).toBe(409);
        await contactPage
            .getByRole("dialog", { name: "Error" })
            .getByRole("button", { name: "Close" })
            .click();
        await expect(
            contactPage.getByRole("button", { name: "Cancel recovery" }),
        ).toBeHidden();
        const session = await startRecovery();
        const ownerHeaders = invitation.request().headers();
        const approved = await page.request.post(
            new URL("approve-recovery", invitation.url()).href,
            {
                headers: {
                    "X-Auth-Token": ownerHeaders["x-auth-token"]!,
                    "X-Client-Package": ownerHeaders["x-client-package"]!,
                },
                data: {
                    id: session.id,
                    userID: session.user.id,
                    emergencyContactID: session.emergencyContact.id,
                },
            },
        );
        await expect(approved).toBeOK();

        await contactPage.reload();
        await openLegacy(contactPage, contact.password);
        await ownerRow.click();
        await contactPage
            .getByRole("button", { name: "Recover account" })
            .click();
        const newPassword = owner.password + "-recovered";
        const password = contactPage.getByLabel("Password", { exact: true });
        await password.fill("weak");
        await expect(
            contactPage.getByText("Password strength: Weak"),
        ).toBeVisible();
        await expect(
            contactPage.getByRole("button", { name: "Reset password" }),
        ).toBeDisabled();
        await password.fill(newPassword);
        await contactPage
            .getByLabel("Confirm password", { exact: true })
            .fill(newPassword);
        await contactPage
            .getByRole("button", { name: "Reset password" })
            .click();
        await expect(
            contactPage.getByText("Account recovered", { exact: true }),
        ).toBeVisible();
    } finally {
        await contactPage.close();
    }
});

test("search requires authentication before loading Legacy", async ({
    signedInPage: page,
}) => {
    await page
        .getByRole("button", { name: "Continue with 10 GB plan" })
        .click();
    let requests = 0;
    page.on("request", (request) => {
        if (request.url().endsWith("/emergency-contacts/info")) requests++;
    });
    await page.getByRole("button", { name: "Settings", exact: true }).click();
    await page.getByPlaceholder("Search in Settings").fill("trusted contact");
    await page.getByRole("option", { name: /Legacy/ }).click();
    const password = page
        .getByRole("dialog", { name: "Password" })
        .getByLabel("Password", { exact: true });
    await password.fill("incorrect");
    await page
        .getByRole("button", { name: "Authenticate", exact: true })
        .click();
    await expect(page.getByText(/incorrect password/i)).toBeVisible();
    await page.keyboard.press("Escape");
    await expect(password).toBeHidden();
    await expect(
        page.getByText("Trusted contacts", { exact: true }),
    ).toHaveCount(0);
    expect(requests).toBe(0);
});
