import { fileURLToPath } from "node:url";
import type { PluginOption } from "vite";
import wasm from "vite-plugin-wasm";
import { defineConfig } from "vitest/config";

export default defineConfig({
    oxc: { jsx: { runtime: "automatic" } },
    plugins: [wasm() as PluginOption],
    test: { include: ["tests/**/*.test.{ts,tsx}"] },
    resolve: {
        alias: {
            services: fileURLToPath(new URL("./src/services", import.meta.url)),
            utils: fileURLToPath(new URL("./src/utils", import.meta.url)),
        },
    },
});
