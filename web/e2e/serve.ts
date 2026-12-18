import { fileURLToPath } from "node:url";
import { preview } from "vite";
import { apps } from "./apps.ts";

const name = process.argv[2];
if (!name || !Object.hasOwn(apps, name))
    throw new Error(`Expected an app name: ${Object.keys(apps).join(", ")}`);
const app = apps[name as keyof typeof apps];
const port = Number(process.env.ENTE_E2E_SERVE_PORT) || app.port;

const server = await preview({
    configFile: false,
    envDir: false,
    root: fileURLToPath(new URL(`../apps/${name}/`, import.meta.url)),
    appType: name === "share" || name === "memories" ? "spa" : "mpa",
    build: { outDir: "out" },
    preview: { host: "localhost", port, strictPort: true },
});
server.printUrls();
