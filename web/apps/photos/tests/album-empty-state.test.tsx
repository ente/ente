import { ThemeProvider } from "@mui/material";
import { photosTheme } from "ente-base/components/utils/theme";
import { renderToStaticMarkup } from "react-dom/server";
import { expect, test, vi } from "vitest";
import { AlbumEmptyState } from "../src/components/gallery/sections/albums/AlbumEmptyState";

const isUploadInProgress = vi.hoisted(() => vi.fn(() => false));

vi.mock("ente-base/app", async (importOriginal) => ({
    ...(await importOriginal<typeof import("ente-base/app")>()),
    isDesktop: true,
}));
vi.mock("@/services/upload-manager", () => ({
    uploadManager: { isUploadInProgress, subscribeToUploadActivity: vi.fn() },
}));

const renderAlbum = (onAddPhotos?: () => void) =>
    renderToStaticMarkup(
        <ThemeProvider theme={photosTheme}>
            <AlbumEmptyState onAddPhotos={onAddPhotos} />
        </ThemeProvider>,
    );

test("Add photos stays visible and is disabled only during an upload", () => {
    for (const uploading of [false, true, false]) {
        isUploadInProgress.mockReturnValue(uploading);
        const button = /<button[^>]*>/.exec(renderAlbum(vi.fn()))?.[0];
        expect(button).toBeDefined();
        expect(button?.includes(" disabled=")).toBe(uploading);
    }
});

test("empty albums without an add action still omit the button", () => {
    expect(renderAlbum()).not.toContain("<button");
});
