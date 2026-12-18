const baseConfig = require("ente-base/next.config.base.js");

module.exports = {
    ...baseConfig,
    ...(process.env.NEXT_PUBLIC_ENTE_IS_EXTENSION === "1" && {
        assetPrefix: "/next",
        distDir: "dist/extension",
    }),
};
