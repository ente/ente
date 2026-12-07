import { basename } from "node:path";

const routineBinary = (file) =>
    /\.(png|jpe?g|webp|avif|gif|ico|icns|ttf|otf|woff2?|riv|mp3)$/i.test(
        file,
    ) || file.includes("Assets.xcassets/");
const guardrailDirs = [
    "android/checks/",
    "android/scripts/",
    "android/gradle/",
    "apple/checks/",
    "apple/scripts/",
    "mobile/checks/",
    "mobile/scripts/",
    "rust/checks/",
    "rust/scripts/",
    "web/checks/",
    "web/scripts/",
    "server/scripts/",
    "web/packages/build-config/",
];
const guardrailFiles = new Set([
    "AGENTS.md",
    "AGENTS.override.md",
    "apple/Package.swift",
    "rust/crates/core/Cargo.toml",
    ".swift-format",
    ".swiftlint.yml",
    "rustfmt.toml",
    ".rustfmt.toml",
    "eslint.config.mjs",
    "eslint-suppressions.json",
    "android/checks/lint-exceptions/suppressions.json",
    "apple/checks/lint-exceptions/suppressions.json",
    "rust/checks/lint-exceptions/suppressions.json",
    "web/checks/lint-exceptions/suppressions.json",
    ".prettierrc.json",
    "analysis_options.yaml",
]);
const androidConfigFiles = new Set([
    "build.gradle",
    "build.gradle.kts",
    "settings.gradle",
    "settings.gradle.kts",
    "gradle.properties",
    "detekt.yml",
    "detekt.yaml",
    "lint.xml",
    "gradlew",
    "gradlew.bat",
    "verification-metadata.xml",
]);
const configFile =
    /(^|\/)(\.gitattributes|\.?clippy\.toml|rust-toolchain\.toml|\.cargo\/(config|audit)\.toml|\.npmrc|\.nvmrc|\.tool-versions|\.node-version|\.python-version|gradle-wrapper\.properties)$/;

const normalizeGradleVersions = (text) =>
    text
        .replace(
            /^([ \t]*versionName\s*=?\s*["'])\d[\w.+-]*(?=["']$)/gm,
            (_, prefix) => `${prefix}0`,
        )
        .replace(
            /^([ \t]*versionCode\b\s*=?\s*(?:[^\n]*\?:\s*)?)\d+$/gm,
            (_, prefix) => `${prefix}0`,
        );

export function checkFiles({ files, readVersions }) {
    const binaries = files
        .filter(
            ({ path, binary, deleted }) =>
                binary && !deleted && !routineBinary(path),
        )
        .map(({ path, size }) => ({ path, size }));
    const large = files
        .filter(({ added, size }) => added && size > 1024 * 1024)
        .map(({ path, size }) => ({ path, size }));
    const guardrails = files
        .filter(
            ({ path, added }) =>
                path.startsWith(".github/") ||
                (!added && guardrailDirs.some((dir) => path.startsWith(dir))) ||
                guardrailFiles.has(path) ||
                guardrailFiles.has(basename(path)) ||
                (path.startsWith("android/") &&
                    androidConfigFiles.has(basename(path))),
        )
        .filter(({ path, added, deleted }) => {
            if (added || deleted || !/\.gradle(\.kts)?$/.test(path))
                return true;
            const { before, after } = readVersions(path);
            return (
                normalizeGradleVersions(before) !==
                normalizeGradleVersions(after)
            );
        })
        .map(({ path }) => path);
    const configs = files
        .filter(({ path }) => configFile.test(path))
        .map(({ path }) => path);
    const readmes = files
        .filter(({ path }) => /^readme/i.test(basename(path)))
        .map(({ path }) => path);
    return { binaries, large, guardrails, configs, readmes };
}
