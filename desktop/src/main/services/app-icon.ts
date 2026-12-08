import { nativeImage, type NativeImage } from "electron/common";
import { app, powerMonitor, type BrowserWindow } from "electron/main";
import path from "node:path";
import log from "../log";
import { isDev } from "../utils/electron";

const maxTimeout = 2_147_483_647;

export const setupSeasonalAppIcon = (
    window: BrowserWindow,
    regularWindowIcon: NativeImage,
) => {
    const dock = app.dock;
    if (!dock && process.platform !== "win32" && process.platform !== "linux") {
        return;
    }

    const resources = isDev ? "build" : process.resourcesPath;
    let regularIcon = dock ? undefined : regularWindowIcon;
    let seasonalIcon: NativeImage | undefined;
    let showingSeasonalIcon = false;
    let timer: NodeJS.Timeout | undefined;

    const refresh = () => {
        clearTimeout(timer);
        // Construct both dates in local time, including after a time zone change.
        const now = Date.now();
        const start = new Date(2026, 11, 25).getTime();
        const end = new Date(2027, 0, 2).getTime();
        const inSeason = now >= start && now < end;

        if (inSeason !== showingSeasonalIcon) {
            if (inSeason && !seasonalIcon) {
                const icon = nativeImage.createFromPath(
                    path.join(
                        resources,
                        dock
                            ? "dock-icon-christmas.png"
                            : "window-icon-christmas.png",
                    ),
                );
                const normal =
                    regularIcon ??
                    nativeImage.createFromPath(
                        path.join(resources, "dock-icon.png"),
                    );
                if (icon.isEmpty() || normal.isEmpty()) {
                    log.warn(
                        "Could not load app icons for the seasonal switch",
                    );
                } else {
                    seasonalIcon = icon;
                    regularIcon = normal;
                }
            }

            const icon = inSeason ? seasonalIcon : regularIcon;
            if (icon) {
                if (dock) dock.setIcon(icon);
                else window.setIcon(icon);
                showingSeasonalIcon = inSeason;
            }
        }

        const nextChange = now < start ? start : end;
        if (now < nextChange) {
            timer = setTimeout(refresh, Math.min(nextChange - now, maxTimeout));
        }
    };

    refresh();
    window.on("focus", refresh);
    powerMonitor.on("resume", refresh);
    window.once("closed", () => {
        clearTimeout(timer);
        powerMonitor.off("resume", refresh);
    });
};
