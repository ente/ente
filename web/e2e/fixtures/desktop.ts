import {
    test as base,
    _electron as electron,
    expect,
    type ElectronApplication,
    type Page,
} from "@playwright/test";
import { mkdir, mkdtemp, realpath, rm, symlink } from "node:fs/promises";
import { createRequire } from "node:module";
import os from "node:os";
import path from "node:path";

export const rendererURL = (pathname: string) =>
    new URL(pathname, "ente://app").href;

interface ElectronMain {
    app: { getPath: (name: string) => string };
    BrowserWindow: {
        getAllWindows: () => {
            webContents: { closeDevTools: () => void };
            setContentSize: (width: number, height: number) => void;
        }[];
    };
}

export const launchDesktop = async (
    desktopDir: string,
    userDataDir: string,
) => {
    const electronPath = createRequire(path.join(desktopDir, "package.json"))(
        "electron",
    ) as string;
    const app = await electron.launch({
        executablePath: electronPath,
        args: [desktopDir, `--user-data-dir=${userDataDir}`],
        cwd: desktopDir,
        locale: "en-US",
    });
    const actual = await app.evaluate(({ app }: ElectronMain) =>
        app.getPath("userData"),
    );
    if (actual !== userDataDir) {
        await app.close();
        throw new Error(`Desktop app is using ${actual}, not ${userDataDir}`);
    }
    return app;
};

export const mainWindow = async (app: ElectronApplication) => {
    const find = () =>
        app.windows().find((page) => page.url().startsWith("ente://app/"));
    await expect.poll(() => !!find()).toBe(true);
    await app.evaluate(({ BrowserWindow }: ElectronMain) => {
        for (const window of BrowserWindow.getAllWindows()) {
            window.webContents.closeDevTools();
            window.setContentSize(1280, 800);
        }
    });
    return find()!;
};

export const test = base.extend<
    object,
    { desktopDir: string; desktopApp: ElectronApplication; desktopPage: Page }
>({
    desktopDir: ["", { scope: "worker", option: true }],
    desktopApp: [
        async ({ desktopDir }, use) => {
            if (!desktopDir) throw new Error("Run with e2e/desktop.config.ts");
            const userDataDir = await realpath(
                await mkdtemp(path.join(os.tmpdir(), "ente-desktop-e2e-")),
            );
            const assetsCacheDir = path.join(
                desktopDir,
                "node_modules",
                ".cache",
                "ente-e2e-ml-assets",
            );
            await mkdir(assetsCacheDir, { recursive: true });
            await symlink(
                assetsCacheDir,
                path.join(userDataDir, "assets"),
                "junction",
            );
            const app = await launchDesktop(desktopDir, userDataDir);
            try {
                await use(app);
            } finally {
                await app.close();
                await rm(userDataDir, { recursive: true, force: true });
            }
        },
        { scope: "worker", timeout: 120_000 },
    ],
    desktopPage: [
        async ({ desktopApp }, use) => {
            await use(await mainWindow(desktopApp));
        },
        { scope: "worker" },
    ],
});

export { expect } from "@playwright/test";
