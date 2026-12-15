import { spawn, type ChildProcess } from "node:child_process";
import { fileURLToPath } from "node:url";

if (
    !process.env.NEXT_PUBLIC_ENTE_ENDPOINT ||
    !process.env.ENTE_TEST_EMAIL_CODE
) {
    throw new Error(
        "Run npm run test:e2e:desktop to start an isolated test backend before building",
    );
}
const webDir = fileURLToPath(new URL("..", import.meta.url));
const desktopDir = fileURLToPath(new URL("../../desktop/", import.meta.url));
const npmCLI = process.env.npm_execpath;
if (!npmCLI)
    throw new Error("Run this script through npm run test:e2e:desktop");
let child: ChildProcess | undefined;
const state = { interrupted: false };

for (const signal of ["SIGINT", "SIGTERM"] as const) {
    process.on(signal, () => {
        state.interrupted = true;
        child?.kill(signal);
    });
}

const node = process.execPath;
const commands: [string, string[], string, NodeJS.ProcessEnv?][] = [
    [node, ["scripts/postinstall.mjs", "--if-needed"], desktopDir],
    [node, ["scripts/napi.js", "build"], desktopDir],
    [node, ["node_modules/typescript/bin/tsc"], desktopDir],
    [node, [npmCLI, "run", "build:photos"], webDir, { _ENTE_IS_DESKTOP: "1" }],
    [
        node,
        [
            "node_modules/playwright/cli.js",
            "test",
            "--config",
            "e2e/desktop.config.ts",
            ...process.argv.slice(2),
        ],
        webDir,
    ],
];

for (const [command, args, cwd, env] of commands) {
    const status = await new Promise<number>((resolve, reject) => {
        child = spawn(command, args, {
            cwd,
            env: { ...process.env, ...env },
            stdio: "inherit",
        });
        child.once("error", reject);
        child.once("close", (code, signal) => {
            resolve(code ?? (signal === "SIGINT" ? 130 : 1));
        });
    });
    child = undefined;
    if (status !== 0 || state.interrupted) {
        process.exitCode = status || 1;
        break;
    }
}
