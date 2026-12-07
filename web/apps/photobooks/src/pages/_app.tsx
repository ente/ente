import PhotoImportControls from "@/components/PhotoImportControls";
import { BookProvider } from "@/context/BookContext";
import { CurrencyProvider } from "@/context/CurrencyContext";
import { PhotoImportProvider } from "@/hooks/usePhotoImport";
import theme from "@/theme/theme";
import "@fontsource-variable/inter";
import "@fontsource-variable/outfit";
import "@fontsource/gochi-hand";
import { CssBaseline } from "@mui/material";
import { ThemeProvider } from "@mui/material/styles";
import { staticAppTitle } from "ente-base/app";
import { CustomHead } from "ente-base/components/Head";
import { useSetupLogs } from "ente-base/components/utils/hooks-app";
import type { AppProps } from "next/app";
import { useRouter } from "next/router";
import "../globals.css";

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
const canonicalURL = "https://photobooks.ente.com/";
const previewImage = `${canonicalURL}images/photobook-preview.png`;
const previewImageAlt = "Ente Photobooks logo above an open photobook";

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
                    <meta name="robots" content="noindex, follow" />
                )}
            </CustomHead>
            <CssBaseline enableColorScheme />
            <CurrencyProvider>
                <BookProvider>
                    <PhotoImportProvider>
                        <Component {...pageProps} />
                        <PhotoImportControls />
                    </PhotoImportProvider>
                </BookProvider>
            </CurrencyProvider>
        </ThemeProvider>
    );
}
