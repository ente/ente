import { createAccount, signUp } from "../../../e2e/fixtures/account";
import { expect, test } from "../../../e2e/fixtures/test";

test("signs in on another device with the PQ token", async ({
    page,
    browser,
    baseURL,
}) => {
    const account = createAccount();
    const pqKey = page.waitForResponse(
        (response) =>
            new URL(response.url()).pathname === "/users/pq-key" &&
            response.ok(),
        { timeout: 0 },
    );
    await signUp(page, account);
    await page
        .getByRole("button", { name: "Continue with 10 GB plan" })
        .click();
    await pqKey;

    const second = await browser.newPage({ baseURL });
    await second.goto("/login");
    const email = second.getByLabel("Email address", { exact: true });
    await email.fill(account.email);
    await email.press("Enter");
    const signIn = second.waitForResponse(
        (response) =>
            new URL(response.url()).pathname === "/users/srp/verify-session",
        { timeout: 0 },
    );
    const password = second.getByLabel("Password", { exact: true });
    await password.fill(account.password);
    await password.press("Enter");
    const response = (await (await signIn).json()) as Record<string, unknown>;
    expect(response.pqEncryptedToken).toBeTruthy();
    expect(response.encryptedToken).toBeUndefined();
    await expect(second).toHaveURL(/\/gallery$/);
    await expect(
        second.getByText("Upload your first photo", { exact: true }),
    ).toBeVisible();
});
