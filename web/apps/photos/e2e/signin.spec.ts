import { createAccount, signUp } from "../../../e2e/fixtures/account";
import { expect, test } from "../../../e2e/fixtures/test";
import { signInWithPQToken } from "./account";

test("signs in on another device with the PQ token", async ({
    page,
    browser,
    baseURL,
}) => {
    const account = createAccount();
    await signUp(page, account);

    const second = await browser.newPage({ baseURL });
    await signInWithPQToken(second, account);
    await expect(second).toHaveURL(/\/gallery$/);
    await expect(
        second.getByText("Upload your first photo", { exact: true }),
    ).toBeVisible();
});
