import { uiColors } from "@/theme/colors";
import theme from "@/theme/theme";
import "@fontsource-variable/inter";
import "@fontsource-variable/outfit";
import "@fontsource/gochi-hand";
import { CssBaseline, GlobalStyles } from "@mui/material";
import { ThemeProvider } from "@mui/material/styles";
import { staticAppTitle } from "ente-base/app";
import { CustomHead } from "ente-base/components/Head";
import { useSetupLogs } from "ente-base/components/utils/hooks-app";
import "ente-photobook/brand.css";
import "ente-photobook/cover.css";
import type { AppProps } from "next/app";
import dynamic from "next/dynamic";
import { useRouter } from "next/router";
import "../globals.css";

const BookProviders = dynamic(() => import("@/context/BookProviders"), {
    ssr: false,
});

const landingFontURLs = [
    new URL(
        "@fontsource-variable/outfit/files/outfit-latin-wght-normal.woff2",
        import.meta.url,
    ).href,
    new URL(
        "@fontsource/gochi-hand/files/gochi-hand-latin-400-normal.woff2",
        import.meta.url,
    ).href,
    new URL(
        "@fontsource-variable/inter/files/inter-latin-wght-normal.woff2",
        import.meta.url,
    ).href,
];

const description =
    "Turn your favorite moments into a layflat photobook. Add your photos, customize the pages, and have it delivered to your door.";
const canonicalURL = "https://photobook.ente.com/";
const previewImage = `${canonicalURL}images/photobook-preview.png`;
const previewImageAlt = "Ente Photobook logo above an open photobook";

export default function App({ Component, pageProps }: AppProps) {
    useSetupLogs({ disableDiskLogs: true });
    const { pathname } = useRouter();
    return (
        <ThemeProvider theme={theme} defaultMode="dark" storageManager={null}>
            <CustomHead title={staticAppTitle} description={description}>
                <link rel="apple-touch-icon" href="/icon-192x192.png" />
                {pathname === "/" && (
                    <>
                        {landingFontURLs.map((href) => (
                            <link
                                key={href}
                                rel="preload"
                                href={href}
                                as="font"
                                type="font/woff2"
                                crossOrigin="anonymous"
                            />
                        ))}
                        <link rel="canonical" href={canonicalURL} />
                        <meta property="og:type" content="website" />
                        <meta
                            property="og:site_name"
                            content={staticAppTitle}
                        />
                        <meta property="og:title" content={staticAppTitle} />
                        <meta property="og:description" content={description} />
                        <meta property="og:url" content={canonicalURL} />
                        <meta property="og:image" content={previewImage} />
                        <meta property="og:image:type" content="image/png" />
                        <meta property="og:image:width" content="1200" />
                        <meta property="og:image:height" content="630" />
                        <meta
                            property="og:image:alt"
                            content={previewImageAlt}
                        />
                        <meta
                            name="twitter:card"
                            content="summary_large_image"
                        />
                        <meta name="twitter:title" content={staticAppTitle} />
                        <meta
                            name="twitter:description"
                            content={description}
                        />
                        <meta name="twitter:image" content={previewImage} />
                        <meta
                            name="twitter:image:alt"
                            content={previewImageAlt}
                        />
                    </>
                )}
                {pathname === "/app" && (
                    <>
                        <style>{`html { background-color: ${uiColors.background}; }`}</style>
                        <meta name="robots" content="noindex, follow" />
                    </>
                )}
            </CustomHead>
            <CssBaseline enableColorScheme />
            {pathname === "/" && (
                <GlobalStyles
                    styles={{
                        "html, html body": {
                            backgroundColor: "#f6f4ee",
                            colorScheme: "light",
                        },
                        "@media (min-width: 901px) and (prefers-reduced-motion: reduce)":
                            {
                                "html, html body": {
                                    backgroundColor: "#17b02f",
                                },
                            },
                    }}
                />
            )}
            <BookProviders>
                <Component {...pageProps} />
            </BookProviders>
        </ThemeProvider>
    );
}
