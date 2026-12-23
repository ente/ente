const baseConfig = require("ente-base/next.config.base.js");

module.exports = {
    ...baseConfig,
    ...(process.env.NEXT_PUBLIC_ENTE_IS_EXTENSION === "1" && {
        assetPrefix: "/next",
        env: {
            ...baseConfig.env,
            gitSHA: process.env.GITHUB_SHA ?? baseConfig.env.gitSHA,
        },
        generateBuildId: () => process.env.GITHUB_SHA ?? null,
        distDir: process.env.ENTE_AUTH_EXTENSION_DIST_DIR ?? "dist/extension",
    }),
};
