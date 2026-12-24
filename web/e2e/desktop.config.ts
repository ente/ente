import { defineConfig } from "@playwright/test";
import { fileURLToPath } from "node:url";
import type { test } from "./fixtures/desktop.ts";

const desktopRendererPort = 3008;

export default defineConfig<Parameters<typeof test.use>[0]>({
    testDir: "../apps/photos/desktop-e2e",
    outputDir: "./test-results/desktop",
    forbidOnly: !!process.env.CI,
    workers: 1,
    retries: 0,
    timeout: 600_000,
    expect: { timeout: 30_000 },
    reporter: [
        ["list"],
        ["html", { outputFolder: "playwright-report/desktop", open: "never" }],
    ],
    use: {
        desktopDir: fileURLToPath(new URL("../../desktop/", import.meta.url)),
        trace: "retain-on-failure",
        screenshot: "only-on-failure",
    },
    webServer: {
        command: "node e2e/serve.ts photos",
        cwd: fileURLToPath(new URL("..", import.meta.url)),
        env: { ENTE_E2E_SERVE_PORT: String(desktopRendererPort) },
        url: `http://localhost:${desktopRendererPort}/signup`,
        reuseExistingServer: false,
        timeout: 180_000,
    },
});
