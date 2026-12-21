import { BrowserWindow, app, protocol } from "electron/main";
import { spawnSync } from "node:child_process";
import {
    existsSync,
    readFileSync,
    renameSync,
    rmSync,
    writeFileSync,
} from "node:fs";
import path from "node:path";
import { z } from "zod";
import log from "../log";
import { rendererURL } from "../renderer";
import { clearStores } from "./store";

const migrationSwitch = "ente-account-storage-migration";
const preservedKeys = ["logs", "export"] as const;
const PreservedStorage = z.array(z.tuple([z.enum(preservedKeys), z.string()]));
const backupPath = () =>
    path.join(
        app.getPath("sessionData"),
        "account-storage-reset-v1-backup.json",
    );
export const resetAccountStorageIfNeeded = () => {
    const sessionData = app.getPath("sessionData");
    const marker = path.join(sessionData, "account-storage-reset-v1");
    const backup = backupPath();
    if (!existsSync(marker)) {
        // Keep the backup until the restored profile is closed and the reset is marked complete.
        if (
            !existsSync(backup) &&
            existsSync(path.join(sessionData, "Local Storage"))
        ) {
            runMigrationProcess("backup");
        }
        clearStores();
        for (const directory of [
            "Session Storage",
            "Local Storage",
            "IndexedDB",
        ]) {
            rmSync(path.join(sessionData, directory), {
                force: true,
                recursive: true,
            });
        }
        if (existsSync(backup)) runMigrationProcess("restore");
        writeFileSync(marker, "", { flag: "wx" });
    }
    rmSync(backup, { force: true });
};
const runMigrationProcess = (step: "backup" | "restore") => {
    // Chromium must close the profile before the main process can delete its databases.
    const result = spawnSync(
        process.execPath,
        [
            ...(app.isPackaged ? [] : [app.getAppPath()]),
            `--user-data-dir=${app.getPath("userData")}`,
            `--${migrationSwitch}=${step}`,
        ],
        { stdio: "ignore", timeout: 30_000, windowsHide: true },
    );
    if (result.error) throw result.error;
    if (result.status !== 0)
        throw new Error(
            `Account storage ${step} failed (${result.status ?? result.signal})`,
        );
};
export const runAccountStorageMigrationIfRequested = () => {
    const step = app.commandLine.getSwitchValue(migrationSwitch);
    if (step !== "backup" && step !== "restore") return false;
    protocol.registerSchemesAsPrivileged([
        { scheme: "ente", privileges: { standard: true, secure: true } },
    ]);
    void app
        .whenReady()
        .then(async () => {
            protocol.handle(
                "ente",
                () =>
                    new Response("<!doctype html>", {
                        headers: { "Content-Type": "text/html" },
                    }),
            );
            const window = new BrowserWindow({
                show: false,
                webPreferences: { sandbox: true },
            });
            await window.loadURL(rendererURL);
            const backup = backupPath();
            if (step === "backup") {
                const values: unknown = await window.webContents
                    .executeJavaScript(`${JSON.stringify(preservedKeys)}.flatMap((key) => {
                    const value = localStorage.getItem(key);
                    return value === null ? [] : [[key, value]];
                })`);
                const temporaryBackup = `${backup}.tmp`;
                writeFileSync(
                    temporaryBackup,
                    JSON.stringify(PreservedStorage.parse(values)),
                    { mode: 0o600, flush: true },
                );
                renameSync(temporaryBackup, backup);
            } else {
                const values = PreservedStorage.parse(
                    JSON.parse(readFileSync(backup, "utf8")),
                );
                await window.webContents.executeJavaScript(
                    `${JSON.stringify(values)}.forEach(([key, value]) => localStorage.setItem(key, value))`,
                );
                window.webContents.session.flushStorageData();
            }
            app.quit();
        })
        .catch((error: unknown) => {
            log.error(`Account storage ${step} failed`, error);
            app.exit(1);
        });
    return true;
};
