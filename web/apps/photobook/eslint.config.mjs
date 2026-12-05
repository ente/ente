import baseConfig from "ente-build-config/eslintrc-next-app.mjs";
import tseslint from "typescript-eslint";

export default [
    ...baseConfig,
    {
        ...tseslint.configs.disableTypeChecked,
        files: ["src/components/landing/animations.js"],
        languageOptions: {
            ...tseslint.configs.disableTypeChecked.languageOptions,
            globals: {
                AbortController: "readonly",
                CSS: "readonly",
                Path2D: "readonly",
                Event: "readonly",
                document: "readonly",
                window: "readonly",
                matchMedia: "readonly",
                devicePixelRatio: "readonly",
                innerWidth: "readonly",
                innerHeight: "readonly",
                scrollX: "readonly",
                scrollY: "readonly",
                getComputedStyle: "readonly",
                Image: "readonly",
                performance: "readonly",
                scrollTo: "readonly",
                dispatchEvent: "readonly",
            },
        },
    },
];
