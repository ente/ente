import { execFileSync } from "node:child_process";
import { mkdtempDisposableSync, renameSync } from "node:fs";

const npm = (...args: string[]) =>
    execFileSync(process.execPath, [process.env.npm_execpath!, ...args], {
        stdio: "inherit",
    });

npm("run", "build:prelogin-wasm");
npm(
    "run",
    "build",
    "--workspace",
    "ente-space-wasm",
    "--",
    "--features",
    "ente-space/pq-cutoff-preview",
);
npm("exec", "--workspace", "space", "--", "next", "build", "--webpack");
const staged = mkdtempDisposableSync("apps/space/.cutoff-");
try {
    renameSync("apps/space/out", staged.path + "/out");
    npm("run", "build:space");
    renameSync(staged.path + "/out", "apps/space/out/cutoff");
} finally {
    staged.remove();
}
