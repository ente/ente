import { app } from "electron/main";
import { existsSync, rmSync, writeFileSync } from "node:fs";
import path from "node:path";
import { clearStores } from "./store";

const accountStorageResetMarkerPath = () =>
    path.join(app.getPath("sessionData"), "account-storage-reset-v1");

export const resetAccountStorageIfNeeded = () => {
    const marker = accountStorageResetMarkerPath();
    if (existsSync(marker)) return;

    clearStores();
    const sessionData = app.getPath("sessionData");
    for (const directory of ["Session Storage", "Local Storage", "IndexedDB"]) {
        rmSync(path.join(sessionData, directory), {
            force: true,
            recursive: true,
        });
    }
    writeFileSync(marker, "", { flag: "wx" });
};
