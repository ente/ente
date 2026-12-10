import { TOTP } from "otpauth";
import {
    createAccount,
    enterEmailCode,
    signUp,
} from "../../../e2e/fixtures/account";
import { expect, test } from "../../../e2e/fixtures/test";
import { enterEmail, logout, signIn, signInWithPQToken } from "./account";

test("recovers the account with the recovery key and sets a new password", async ({
    page,
}) => {
    const account = createAccount();
    const recoveryKey = await signUp(page, account);
    await page
        .getByRole("button", { name: "Continue with 10 GB plan" })
        .click();
    await logout(page);

    await enterEmail(page, account.email);
    await page
        .getByRole("button", { name: "Forgot password", exact: true })
        .click();
    await enterEmailCode(page);
    await page.getByLabel("Recovery key", { exact: true }).fill(recoveryKey);
    await page.getByRole("button", { name: "Recover", exact: true }).click();

    const password = account.password + "-recovered";
    await page.getByLabel("Password", { exact: true }).fill(password);
    await page.getByLabel("Confirm password", { exact: true }).fill(password);
    await page
        .getByRole("button", { name: "Change password", exact: true })
        .click();
    await logout(page);

    await signInWithPQToken(page, { ...account, password });
    await expect(
        page.getByText("Upload your first photo", { exact: true }),
    ).toBeVisible();
});

test("recovers two-factor with the recovery key", async ({ page }) => {
    const account = createAccount();
    const recoveryKey = await signUp(page, account);
    await page
        .getByRole("button", { name: "Continue with 10 GB plan" })
        .click();
    await page.getByRole("button", { name: "Settings", exact: true }).click();
    await page.getByRole("button", { name: "Account", exact: true }).click();
    await page.getByLabel("Two-factor", { exact: true }).click();
    await page
        .getByRole("button", { name: "Enter the code manually", exact: true })
        .click();
    const secret = await page.getByText(/^[A-Z2-7]{32}$/).innerText();
    const code = new TOTP({ secret }).generate();
    for (let i = 0; i < code.length; i++) {
        await page
            .getByLabel(`Please enter OTP character ${i + 1}`, { exact: true })
            .fill(code[i]!);
    }
    await logout(page);

    await signIn(page, account);
    await page
        .getByRole("button", { name: "Lost two-factor device", exact: true })
        .click();
    await page.getByLabel("Recovery key", { exact: true }).fill(recoveryKey);
    await page.getByRole("button", { name: "Recover", exact: true }).click();
    await expect(
        page.getByText("Upload your first photo", { exact: true }),
    ).toBeVisible();
});
