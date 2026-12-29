import { createAccount, signUp } from "../../../e2e/fixtures/account";
import { expect, rendererURL, test } from "../../../e2e/fixtures/desktop";

test("Legacy falls back to the account password without App Lock", async ({
    desktopPage: page,
}) => {
    const account = createAccount();
    await signUp(page, account, rendererURL("/signup"));
    await page
        .getByRole("button", { name: "Continue with 10 GB plan" })
        .click();
    await page.getByRole("button", { name: "Settings", exact: true }).click();
    await page.getByText("Legacy", { exact: true }).click();
    await page
        .getByRole("dialog", { name: "Password" })
        .getByLabel("Password", { exact: true })
        .fill(account.password);
    await page
        .getByRole("button", { name: "Authenticate", exact: true })
        .click();
    await expect(
        page.getByRole("button", { name: "Add trusted contact" }),
    ).toBeEnabled();
    await page.getByRole("button", { name: "Add trusted contact" }).click();
    const email = page.getByLabel("Email address", { exact: true });
    await expect(email).toBeFocused();
    await page.keyboard.type("invalid");
    await email.press("Enter");
    await expect(
        page.getByText("Enter a valid email address", { exact: true }),
    ).toBeVisible();
    const back = page.getByRole("button", { name: "Go back", exact: true });
    await expect(back).toHaveCount(1);
    await back.click();
    await expect(
        page.getByText("Trusted contacts", { exact: true }),
    ).toBeVisible();
});
