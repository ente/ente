import { streamEncryptionChunkSize } from "ente-base/crypto/types";
import {
    detectFileTypeInfo,
    detectFileTypeInfoFromChunk,
    isFileTypeNotSupportedError,
} from "ente-gallery/utils/detect-type";
import { FileType } from "ente-media/file-type";
import { describe, expect, test } from "vitest";

const detect = (name: string, header: number[], fileSize?: number) => {
    const chunk = new Uint8Array(streamEncryptionChunkSize);
    chunk.set(header);
    return detectFileTypeInfoFromChunk(
        () => Promise.resolve(chunk),
        name,
        fileSize,
    );
};

describe("TIFF and DNG detection", () => {
    const directoryOffset = streamEncryptionChunkSize + 1024;
    const fileSize = directoryOffset + 256;
    const header = (littleEndian: boolean) => {
        const bytes = new Uint8Array(8);
        bytes.set(littleEndian ? [0x49, 0x49, 42, 0] : [0x4d, 0x4d, 0, 42]);
        new DataView(bytes.buffer).setUint32(4, directoryOffset, littleEndian);
        return Array.from(bytes);
    };
    const littleEndian = header(true);
    const bigEndian = header(false);

    test.each([
        ["scan.tif", littleEndian, "tif", "image/tiff"],
        ["scan.TIFF", bigEndian, "tif", "image/tiff"],
        ["camera.DNG", littleEndian, "dng", "image/x-adobe-dng"],
    ] as const)(
        "recognises %s with a directory beyond the first upload chunk",
        async (name, header, extension, mimeType) => {
            await expect(detect(name, header, fileSize)).resolves.toEqual({
                fileType: FileType.image,
                extension,
                mimeType,
            });
        },
    );

    test("recognises a late directory when reading a file for viewing", async () => {
        const bytes = new Uint8Array(8192);
        bytes.set([0x49, 0x49, 42, 0]);
        new DataView(bytes.buffer).setUint32(4, 5000, true);
        const file = new File([bytes], "scan.tif");
        await expect(detectFileTypeInfo(file)).resolves.toMatchObject({
            mimeType: "image/tiff",
        });
    });

    test.each([true, false])(
        "handles a directory split across chunks (little endian: %s)",
        async (littleEndian) => {
            const chunk = new Uint8Array(4100);
            chunk.set(littleEndian ? [0x49, 0x49, 42, 0] : [0x4d, 0x4d, 0, 42]);
            const view = new DataView(chunk.buffer);
            view.setUint32(4, 4090, littleEndian);
            view.setUint16(4090, 10, littleEndian);
            const read = () => Promise.resolve(chunk);
            await expect(
                detectFileTypeInfoFromChunk(read, "camera.dng", 4216),
            ).resolves.toMatchObject({ mimeType: "image/x-adobe-dng" });
            await expect(
                detectFileTypeInfoFromChunk(read, "camera.dng", 4100),
            ).rejects.toThrow("Could not deduce");
        },
    );

    test("skips the late directory fallback without a file size", async () => {
        await expect(detect("scan.tif", littleEndian)).rejects.toThrow(
            "Could not deduce",
        );
    });

    test.each([
        ["scan.tif", streamEncryptionChunkSize],
        ["scan.tiff", directoryOffset],
        ["camera.dng", directoryOffset + 1],
    ] as const)(
        "rejects %s without room for the directory entry count",
        async (name, fileSize) => {
            await expect(detect(name, littleEndian, fileSize)).rejects.toThrow(
                "Could not deduce",
            );
        },
    );

    test.each(["scan.tif", "scan.tiff", "camera.dng"])(
        "rejects non-image data named %s",
        async (name) => {
            await expect(detect(name, [], fileSize)).rejects.toThrow(
                "Could not deduce",
            );
        },
    );

    test("prefers a detected TIFF over a DNG extension", async () => {
        await expect(
            detect("camera.dng", [0x49, 0x49, 42, 0, 8, 0, 0, 0]),
        ).resolves.toMatchObject({ mimeType: "image/tiff" });
    });
});

describe("undetectable files", () => {
    const text = Array.from(new TextEncoder().encode("a,b,c\n1,2,3\n"));
    const detectionError = (promise: Promise<unknown>) =>
        promise.then(
            () => undefined,
            (e: unknown) => e,
        );

    test.each(["script.js", "data.csv", "VTS_01_0.IFO", "feed.xml", "README"])(
        "reports %s as unsupported",
        async (name) => {
            const e = await detectionError(detect(name, text));
            expect(isFileTypeNotSupportedError(e)).toBe(true);
        },
    );

    test("reports an empty file without an extension as unsupported", async () => {
        const e = await detectionError(
            detectFileTypeInfoFromChunk(
                () => Promise.resolve(undefined),
                "empty",
                0,
            ),
        );
        expect(isFileTypeNotSupportedError(e)).toBe(true);
    });

    test.each([
        "photo.heic",
        "photo.PNG",
        "photo.avif",
        "video.mkv",
        "video.mpeg",
        "video.MTS",
        "camera.cr2",
    ])(
        "does not report damaged media named %s as unsupported",
        async (name) => {
            const e = await detectionError(detect(name, []));
            expect(e).toBeInstanceOf(Error);
            expect(isFileTypeNotSupportedError(e)).toBe(false);
        },
    );

    test("does not report a missing chunk of a non-empty file as unsupported", async () => {
        const e = await detectionError(
            detectFileTypeInfoFromChunk(
                () => Promise.resolve(undefined),
                "script.js",
                12,
            ),
        );
        expect(e).toBeInstanceOf(Error);
        expect(isFileTypeNotSupportedError(e)).toBe(false);
    });

    test("does not report a read error as unsupported", async () => {
        const readError = new Error("read failed");
        const e = await detectionError(
            detectFileTypeInfoFromChunk(
                () => Promise.reject(readError),
                "script.js",
            ),
        );
        expect(e).toBe(readError);
    });
});
