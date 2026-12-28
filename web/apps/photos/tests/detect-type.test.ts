import { detectFileTypeInfoFromChunk } from "ente-gallery/utils/detect-type";
import { FileType } from "ente-media/file-type";
import { describe, expect, test } from "vitest";

const detect = (name: string, header: number[]) => {
    const chunk = new Uint8Array(4100);
    chunk.set(header);
    return detectFileTypeInfoFromChunk(async () => chunk, name);
};

describe("TIFF and DNG detection", () => {
    const littleEndian = [0x49, 0x49, 42, 0, 0, 0, 0x10, 0];
    const bigEndian = [0x4d, 0x4d, 0, 42, 0, 0x10, 0, 0];

    test.each([
        ["scan.tif", littleEndian, "tif", "image/tiff"],
        ["scan.TIFF", bigEndian, "tif", "image/tiff"],
        ["camera.DNG", littleEndian, "dng", "image/x-adobe-dng"],
    ] as const)(
        "recognises %s with a directory beyond the chunk",
        async (name, header, extension, mimeType) => {
            await expect(detect(name, header)).resolves.toEqual({
                fileType: FileType.image,
                extension,
                mimeType,
            });
        },
    );

    test.each(["scan.tif", "scan.tiff", "camera.dng"])(
        "rejects non-image data named %s",
        async (name) => {
            await expect(detect(name, [])).rejects.toThrow("Could not deduce");
        },
    );

    test("prefers a detected TIFF over a DNG extension", async () => {
        await expect(
            detect("camera.dng", [0x49, 0x49, 42, 0, 8, 0, 0, 0]),
        ).resolves.toMatchObject({ mimeType: "image/tiff" });
    });
});
