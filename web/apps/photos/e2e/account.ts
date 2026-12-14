import { expect, type Page } from "@playwright/test";
import type { Account } from "../../../e2e/fixtures/account";

export const enterEmail = async (page: Page, email: string) => {
    await page.goto("/login");
    const field = page.getByLabel("Email address", { exact: true });
    await field.fill(email);
    await field.press("Enter");
};

export const signIn = async (page: Page, account: Account) => {
    await enterEmail(page, account.email);
    const password = page.getByLabel("Password", { exact: true });
    await password.fill(account.password);
    await password.press("Enter");
};

export const logout = async (page: Page) => {
    await page.getByRole("button", { name: "Settings", exact: true }).click();
    await page.getByRole("button", { name: "Logout", exact: true }).click();
    await page
        .getByRole("dialog")
        .filter({ hasText: "Are you sure you want to logout?" })
        .getByRole("button", { name: "Logout", exact: true })
        .click();
    await expect(page).toHaveURL("/");
};

export const signInWithPQToken = async (page: Page, account: Account) => {
    const [verified] = await Promise.all([
        page.waitForResponse(
            (response) =>
                new URL(response.url()).pathname ===
                "/users/srp/verify-session",
            { timeout: 0 },
        ),
        signIn(page, account),
    ]);
    const response = (await verified.json()) as Record<string, unknown>;
    expect(response.pqEncryptedToken).toBeTruthy();
    expect(response.encryptedToken).toBeUndefined();
};
