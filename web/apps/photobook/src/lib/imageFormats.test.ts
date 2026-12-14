import { expect, test } from "vitest";
import { imageMimeType, isSupportedImage } from "./imageFormats";

test.each([
    "photo.JPG",
    "photo.jpeg",
    "photo.jfif",
    "photo.png",
    "photo.webp",
    "photo.gif",
    "photo.bmp",
    "photo.avif",
    "photo.HEIC",
    "photo.heif",
])("accepts %s", (name) => {
    expect(isSupportedImage(name)).toBe(true);
});

test.each([
    "photo.DNG",
    "photo.NEF",
    "photo.crw",
    "photo.arw",
    "photo.tiff",
    "photo.psd",
    "video.mp4",
])("skips %s", (name) => {
    expect(isSupportedImage(name)).toBe(false);
});

test("accepts local images with a MIME type but no extension", () => {
    expect(isSupportedImage("photo", "image/jpeg")).toBe(true);
    expect(isSupportedImage("photo", "image/avif")).toBe(true);
    expect(isSupportedImage("photo", "image/tiff")).toBe(false);
});

test("assigns the correct MIME type to album images", () => {
    expect(imageMimeType("photo.AVIF")).toBe("image/avif");
    expect(imageMimeType("photo.bmp")).toBe("image/bmp");
    expect(imageMimeType("photo.heif")).toBe("image/heif");
    expect(imageMimeType("photo.dng")).toBeUndefined();
});
