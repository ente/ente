import { chromium, expect, test, type Page } from "@playwright/test";
import {
    decryptBox,
    encryptBox,
    encryptMetadataJSON,
    generateKey,
} from "ente-base/crypto/libsodium";
import type { EncryptedBoxB64 } from "ente-base/crypto/types";
import { resolve } from "node:path";
import {
    createAccount,
    signUp,
    type Account,
} from "../../../e2e/fixtures/account";
import { action } from "../extension/manifest.json";

const otpSecret = "JBSWY3DPEHPK3PXP";

const createAccountWithCode = async (page: Page) => {
    const account = createAccount();
    const request = page.waitForRequest("**/authenticator/key");
    await signUp(page, account);
    const keyRequest = await request;
    const requestHeaders = keyRequest.headers();
    const headers = {
        "X-Auth-Token": requestHeaders["x-auth-token"]!,
        "X-Client-Package": requestHeaders["x-client-package"]!,
    };
    const session = await page.evaluate(
        () =>
            JSON.parse(
                sessionStorage.getItem("encryptionKey")!,
            ) as EncryptedBoxB64 & { key: string },
    );
    const masterKey = await decryptBox(session, session.key);
    const key = await generateKey();
    const box = await encryptBox(key, masterKey);
    const code = await encryptMetadataJSON(
        `otpauth://totp/Example:alice?issuer=Example&secret=${otpSecret}`,
        key,
    );
    const api = new URL(keyRequest.url()).origin;
    await page.request.post(`${api}/authenticator/key`, {
        headers,
        data: { encryptedKey: box.encryptedData, header: box.nonce },
        failOnStatusCode: true,
    });
    await page.request.post(`${api}/authenticator/entity`, {
        headers,
        data: {
            encryptedData: code.encryptedData,
            header: code.decryptionHeader,
        },
        failOnStatusCode: true,
    });
    return account;
};

const signIn = async (page: Page, account: Account) => {
    const email = page.getByLabel("Email address", { exact: true });
    await email.fill(account.email);
    await email.press("Enter");
    const password = page.getByLabel("Password", { exact: true });
    await password.fill(account.password);
    await password.press("Enter");
};

const expectCode = async (page: Page) => {
    await expect(
        page.getByRole("button", { name: /Example, alice, \d{3}\s?\d{3}/ }),
    ).toBeVisible();
};

const logout = async (page: Page, email: string) => {
    await page.getByRole("button", { name: "More" }).click();
    const menu = page.getByRole("menu");
    await expect(menu.getByText(email, { exact: true })).toBeVisible();
    await expect(
        menu.getByRole("menuitem", { name: "Get the mobile app" }),
    ).toBeFocused();
    await menu.getByRole("menuitem", { name: "Logout" }).click();
    await page
        .getByRole("dialog")
        .getByRole("button", { name: "Logout" })
        .click();
};

test("Auth Web signs in, decrypts a code and logs out", async ({ page }) => {
    const account = await createAccountWithCode(page);
    await logout(page, account.email);
    await signIn(page, account);
    await expectCode(page);
    await logout(page, account.email);
    await expect(page.getByLabel("Email address")).toBeVisible();
});

test("the extension reuses sign-in, retries loading, locks and logs out", async ({
    page,
}) => {
    const account = await createAccountWithCode(page);
    const context = await chromium.launchPersistentContext("", {
        channel: "chromium",
        ignoreDefaultArgs: ["--disable-extensions"],
    });
    try {
        const browser = context.browser();
        if (!browser) throw new Error("Expected a Chromium browser");

        const cdp = await browser.newBrowserCDPSession();
        const { id } = await cdp.send("Extensions.loadUnpacked", {
            path: resolve(__dirname, "../dist/extension-e2e"),
        });
        const openPopup = async () => {
            const popup = await context.newPage();
            await popup.setViewportSize({ width: 400, height: 600 });
            await popup.goto(
                `chrome-extension://${id}/${action.default_popup}`,
            );
            return popup;
        };
        const login = async () => {
            const popup = await openPopup();
            await Promise.all([
                popup.waitForEvent("close"),
                popup.getByRole("button", { name: "Login" }).click(),
            ]);
        };
        const [signInWindow] = await Promise.all([
            context.waitForEvent("page", {
                predicate: (tab) => tab.url().endsWith("/index.html"),
            }),
            login(),
        ]);
        await expect(signInWindow.getByLabel("Email address")).toBeVisible();
        await login();
        expect(
            context
                .pages()
                .filter((tab) => tab.url().startsWith("chrome-extension://")),
        ).toHaveLength(1);
        const diff = "**/authenticator/entity/diff?*";
        await context.route(diff, (route) => route.abort());
        await Promise.all([
            signInWindow.waitForEvent("close"),
            signIn(signInWindow, account),
        ]);
        const popup = await openPopup();
        await expect(
            popup.getByText("Couldn’t load your codes", { exact: true }),
        ).toBeVisible();
        await context.unroute(diff);
        await popup.getByRole("button", { name: "Retry" }).click();
        await expectCode(popup);
        const stored = await popup.evaluate<Record<string, unknown>>(
            "chrome.storage.local.get(null)",
        );
        expect(stored.authCache).toBeDefined();
        const serialized = JSON.stringify(stored);
        expect(serialized.includes(otpSecret)).toBe(false);
        expect(serialized.includes(account.password)).toBe(false);
        await popup.getByRole("button", { name: "Lock" }).click();
        await popup
            .getByLabel("Password", { exact: true })
            .fill(account.password);
        await popup.getByRole("button", { name: "Unlock" }).click();
        await expectCode(popup);
        await logout(popup, account.email);
        await expect(
            popup.getByRole("button", { name: "Login" }),
        ).toBeVisible();
    } finally {
        await context.close();
    }
});
