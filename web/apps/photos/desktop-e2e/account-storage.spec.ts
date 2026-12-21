import type { ElectronApplication, Page } from "@playwright/test";
import { mkdtemp, readdir, readFile, realpath, rm } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { createAccount, signUp } from "../../../e2e/fixtures/account";
import {
    expect,
    launchDesktop,
    mainWindow,
    rendererURL,
    test,
} from "../../../e2e/fixtures/desktop";

const marker = "account-storage-reset-v1";
const sessionStorageDir = "Session Storage";
const localStorageDir = path.join("Local Storage", "leveldb");
const legacyLogs = JSON.stringify({
    logs: [{ timestamp: 0, logLine: "legacy diagnostic log" }],
});
const legacyExport = JSON.stringify({
    folder: "/legacy-export",
    continuousExport: true,
});

const databaseContains = async (
    profile: string,
    directory: string,
    value: string,
) => {
    const db = path.join(profile, directory);
    const files = await readdir(db).catch((error: unknown) => {
        if (
            error instanceof Error &&
            "code" in error &&
            error.code == "ENOENT"
        ) {
            return [];
        }
        throw error;
    });
    for (const name of files.filter((name) => /\.(log|ldb|sst)$/.test(name))) {
        const contents = await readFile(path.join(db, name));
        if (
            contents.includes(Buffer.from(value)) ||
            contents.includes(Buffer.from(value, "utf16le"))
        ) {
            return true;
        }
    }
    return false;
};

const expectNoSessionKeys = async (page: Page) => {
    expect(
        await page.evaluate(() => [
            sessionStorage.getItem("encryptionKey"),
            sessionStorage.getItem("keyEncryptionKey"),
        ]),
    ).toEqual([null, null]);
};

let profile: string;
let app: ElectronApplication | undefined;

test.beforeEach(async () => {
    profile = await realpath(
        await mkdtemp(path.join(os.tmpdir(), "ente-account-storage-")),
    );
});

test.afterEach(async () => {
    try {
        await app?.close();
    } finally {
        app = undefined;
        await rm(profile, { recursive: true, force: true });
    }
});

test("clears old account data and preserves logs and export settings on upgrade", async ({
    desktopDir,
}) => {
    app = await launchDesktop(desktopDir, profile);
    const page = await mainWindow(app);
    await page.evaluate(
        ({ logs, exportSettings }) => {
            sessionStorage.setItem("encryptionKey", "legacy-test-master-key");
            sessionStorage.setItem("keyEncryptionKey", "legacy-test-kek");
            localStorage.setItem("keyAttributes", "legacy-test-key-attributes");
            localStorage.setItem("logs", logs);
            localStorage.setItem("export", exportSettings);
        },
        { logs: legacyLogs, exportSettings: legacyExport },
    );
    await expect
        .poll(() =>
            databaseContains(profile, sessionStorageDir, "legacy-test-kek"),
        )
        .toBe(true);
    await app.close();
    app = undefined;

    expect(
        await databaseContains(
            profile,
            sessionStorageDir,
            "legacy-test-master-key",
        ),
    ).toBe(true);
    expect(
        await databaseContains(
            profile,
            localStorageDir,
            "legacy-test-key-attributes",
        ),
    ).toBe(true);
    await rm(path.join(profile, marker));

    app = await launchDesktop(desktopDir, profile);
    const upgraded = await mainWindow(app);
    await expectNoSessionKeys(upgraded);
    expect(
        await upgraded.evaluate(() => localStorage.getItem("keyAttributes")),
    ).toBeNull();
    expect(
        await upgraded.evaluate(() => [
            localStorage.getItem("logs"),
            localStorage.getItem("export"),
        ]),
    ).toEqual([legacyLogs, legacyExport]);
    expect(
        await databaseContains(
            profile,
            sessionStorageDir,
            "legacy-test-master-key",
        ),
    ).toBe(false);
    expect(
        await databaseContains(profile, sessionStorageDir, "legacy-test-kek"),
    ).toBe(false);
    expect(
        await databaseContains(
            profile,
            localStorageDir,
            "legacy-test-key-attributes",
        ),
    ).toBe(false);
});

test("keeps keys out of Chromium and logs out without restarting", async ({
    desktopDir,
}) => {
    app = await launchDesktop(desktopDir, profile);
    const page = await mainWindow(app);
    const account = createAccount();
    await signUp(page, account, rendererURL("/signup"));
    await page
        .getByRole("button", { name: "Continue with 10 GB plan" })
        .click();
    await expect(page).toHaveURL(/\/gallery$/);
    await expectNoSessionKeys(page);
    await app.close();
    app = undefined;

    expect(
        await databaseContains(profile, sessionStorageDir, "encryptionKey"),
    ).toBe(false);
    expect(
        await databaseContains(profile, sessionStorageDir, "keyEncryptionKey"),
    ).toBe(false);
    expect(
        await databaseContains(profile, localStorageDir, account.email),
    ).toBe(true);

    app = await launchDesktop(desktopDir, profile);
    const signedIn = await mainWindow(app);
    await expect(signedIn).toHaveURL(/\/gallery$/);
    await expectNoSessionKeys(signedIn);
    await signedIn
        .getByRole("button", { name: "Settings", exact: true })
        .click();
    await signedIn.getByText("Logout", { exact: true }).click();
    await signedIn
        .getByRole("dialog")
        .getByRole("button", { name: "Logout", exact: true })
        .click();
    await expect(
        signedIn.getByLabel("Email address", { exact: true }),
    ).toBeVisible();
    await expectNoSessionKeys(signedIn);
    expect(
        await signedIn.evaluate(() => [
            localStorage.getItem("user"),
            localStorage.getItem("keyAttributes"),
        ]),
    ).toEqual([null, null]);
    expect(await readFile(path.join(profile, marker), "utf8")).toBe("");
    expect(
        JSON.parse(
            await readFile(path.join(profile, "safeStorage.json"), "utf8"),
        ),
    ).toEqual({});
});
