import { execSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";

execSync("npm run build:auth", {
    cwd: path.join(import.meta.dirname, ".."),
    env: { ...process.env, NEXT_PUBLIC_ENTE_IS_EXTENSION: "1" },
    stdio: "inherit",
});

const appDir = path.join(import.meta.dirname, "../apps/auth");
const extensionDir = path.join(appDir, "dist/extension");

fs.renameSync(
    path.join(extensionDir, "_next"),
    path.join(extensionDir, "next"),
);
for (const name of [
    "_headers",
    "_redirects",
    ".well-known",
    "robots.txt",
    "share.html",
    "404.html",
    "passkeys/finish.html",
]) {
    fs.rmSync(path.join(extensionDir, name), { recursive: true, force: true });
}

for (const entry of fs.readdirSync(extensionDir, {
    recursive: true,
    withFileTypes: true,
})) {
    if (!entry.isFile() || !/\.(html|js|css)$/.test(entry.name)) continue;
    const file = path.join(entry.parentPath, entry.name);
    const text = fs.readFileSync(file, "utf8");
    if (text.includes("/_next/"))
        fs.writeFileSync(file, text.replaceAll("/_next/", "/next/"));
}

fs.cpSync(path.join(appDir, "extension"), extensionDir, { recursive: true });

for (const name of fs.readdirSync(extensionDir)) {
    if (name.startsWith("_"))
        throw new Error(`Reserved extension path: ${name}`);
}

const manifest = JSON.parse(
    fs.readFileSync(path.join(extensionDir, "manifest.json"), "utf8"),
);
const popup = path.join(
    extensionDir,
    manifest.action.default_popup.split("?")[0],
);
const html = fs.readFileSync(popup, "utf8");
if (!html.includes("<head>")) throw new Error("Missing popup <head>");
const assets = [...html.matchAll(/(?:src|href)="(\/next\/[^"]+)"/g)];
if (!assets.length || html.includes("/_next/"))
    throw new Error("Unexpected Next.js popup asset paths");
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
