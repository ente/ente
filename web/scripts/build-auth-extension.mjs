import { execSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";

const isE2E = process.env.ENTE_E2E_PROJECT !== undefined;
const distDir = isE2E ? "dist/extension-e2e" : "dist/extension";

execSync("npm run build:auth", {
    cwd: path.join(import.meta.dirname, ".."),
    env: {
        ...process.env,
        NEXT_PUBLIC_ENTE_IS_EXTENSION: "1",
        ENTE_AUTH_EXTENSION_DIST_DIR: distDir,
    },
    stdio: "inherit",
});

const appDir = path.join(import.meta.dirname, "../apps/auth");
const extensionDir = path.join(appDir, distDir);

const nextDir = path.join(extensionDir, "next");
fs.mkdirSync(nextDir, { recursive: true });
fs.renameSync(path.join(extensionDir, "_next"), path.join(nextDir, "_next"));
for (const name of [
    "_headers",
    "_redirects",
    ".well-known",
    "404.html",
    "passkeys/finish.html",
    "robots.txt",
    "share.html",
])
    fs.rmSync(path.join(extensionDir, name), { recursive: true, force: true });

const sourceDir = path.join(appDir, "extension");
const firefoxManifest = path.join(sourceDir, "manifest-firefox.json");
fs.cpSync(sourceDir, extensionDir, {
    recursive: true,
    filter: (file) => file !== firefoxManifest,
});

for (const name of fs.readdirSync(extensionDir))
    if (name.startsWith("_"))
        throw new Error(`Invalid extension root entry: ${name}`);

const popup = path.join(extensionDir, "auth.html");
const html = fs.readFileSync(popup, "utf8");
if (!html.includes("<head>")) throw new Error("Missing popup <head>");
const assets = [
    ...html.matchAll(/(?:src|href)="(\/(?:next\/)?_next\/[^"]+)"/g),
];
if (!assets.length) throw new Error("Missing Next.js popup assets");
for (const [, asset] of assets) {
    if (!fs.existsSync(path.join(extensionDir, asset)))
        throw new Error(`Missing popup asset: ${asset}`);
}
const popupStyle = `<style>
    body { min-width: 400px; min-height: 284px; margin: 0; }
    @keyframes delaySpinner { from { visibility: hidden; } }
    #__next > :has(> [role="progressbar"]) {
        animation: delaySpinner 0s 250ms backwards;
    }
</style>`;
fs.writeFileSync(popup, html.replace("<head>", `<head>${popupStyle}`));

if (!isE2E) {
    const firefoxDir = path.join(appDir, "dist/extension-firefox");
    const manifest = JSON.parse(
        fs.readFileSync(path.join(sourceDir, "manifest.json"), "utf8"),
    );
    const firefox = JSON.parse(fs.readFileSync(firefoxManifest, "utf8"));
    delete manifest.minimum_chrome_version;
    fs.rmSync(firefoxDir, { recursive: true, force: true });
    fs.cpSync(extensionDir, firefoxDir, { recursive: true });
    fs.writeFileSync(
        path.join(firefoxDir, "manifest.json"),
        JSON.stringify({ ...manifest, ...firefox }, null, 4),
    );
}
