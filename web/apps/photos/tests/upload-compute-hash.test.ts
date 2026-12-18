import {
    computeHash,
    encryptFileStream,
    readUploadItem,
} from "ente-gallery/services/upload/upload-service";
import * as nativeStream from "ente-gallery/utils/native-stream";
import { createHash } from "node:crypto";
import { describe, expect, it, vi } from "vitest";

const makePatternBytes = (length: number) => {
    const bytes = new Uint8Array(length);
    for (let i = 0; i < length; i++) {
        bytes[i] = (i * 31 + 7) & 0xff;
    }
    return bytes;
};

const sha256Hex = (bytes: Uint8Array) =>
    createHash("sha256").update(bytes).digest("hex");

const makeHashWorker = () => {
    const chunks: Uint8Array[] = [];
    return {
        chunkHashInit: vi.fn().mockResolvedValue("state"),
        chunkHashUpdate: vi
            .fn()
            .mockImplementation((_state: unknown, chunk: Uint8Array) => {
                chunks.push(chunk);
                return Promise.resolve();
            }),
        chunkHashFinal: vi.fn().mockImplementation(() => {
            const h = createHash("sha256");
            for (const c of chunks) h.update(c);
            return Promise.resolve(h.digest("hex"));
        }),
    };
};

const makeEncryptWorker = () => {
    const encryptedCalls: { chunk: Uint8Array; isFinal: boolean }[] = [];
    return {
        encryptedCalls,
        initChunkEncryption: vi
            .fn()
            .mockResolvedValue({ decryptionHeader: "header", pushState: 1 }),
        initChunkDecryption: vi.fn().mockResolvedValue({ pullState: 1 }),
        encryptStreamChunk: vi
            .fn()
            .mockImplementation(
                (chunk: Uint8Array, _state: number, isFinal: boolean) => {
                    encryptedCalls.push({ chunk, isFinal });
                    const out = new Uint8Array(chunk.length + 17);
                    out.set(chunk, 0);
                    return Promise.resolve(out);
                },
            ),
        decryptStreamChunk: vi.fn(),
    };
};

const readAllChunks = async (stream: ReadableStream<Uint8Array>) => {
    const reader = stream.getReader();
    const out: Uint8Array[] = [];
    while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        out.push(value);
    }
    return out;
};

describe("computeHash and reconciled encryptFileStream", () => {
    it("hashes exact bytes and reconciles shorter materialized stream before encryption", async () => {
        const actualBytes = makePatternBytes(2 * 1024 * 1024);
        const reportedStaleSize = 5 * 1024 * 1024;

        const readStreamSpy = vi
            .spyOn(nativeStream, "readStream")
            .mockImplementation(() =>
                Promise.resolve({
                    response: new Response(
                        new ReadableStream<Uint8Array>({
                            start(controller) {
                                controller.enqueue(actualBytes);
                                controller.close();
                            },
                        }),
                    ),
                    size: reportedStaleSize,
                    lastModifiedMs: 1_700_000_000_000,
                }),
            );

        const prevElectron = globalThis.electron;
        globalThis.electron = {} as typeof globalThis.electron;

        try {
            const hashWorker = makeHashWorker();
            const { hash, byteLength } = await computeHash(
                "/fake/provider/IMG.JPG",
                hashWorker,
            );

            expect(byteLength).toBe(actualBytes.byteLength);
            expect(hash).toBe(sha256Hex(actualBytes));

            const fileStream = await readUploadItem(
                "/fake/provider/IMG.JPG",
                byteLength,
            );
            expect(fileStream.fileSize).toBe(actualBytes.byteLength);
            expect(fileStream.chunkCount).toBe(1);

            const encryptWorker = makeEncryptWorker();
            const { encryptedData } = await encryptFileStream(
                fileStream,
                "key",
                encryptWorker,
                false,
            );
            const encryptedChunks = await readAllChunks(encryptedData.stream);

            expect(encryptedData.chunkCount).toBe(1);
            expect(encryptedChunks).toHaveLength(1);
            expect(encryptWorker.encryptedCalls).toHaveLength(1);
            expect(encryptWorker.encryptedCalls[0]!.isFinal).toBe(true);
            expect(encryptWorker.encryptedCalls[0]!.chunk).toEqual(actualBytes);
        } finally {
            globalThis.electron = prevElectron;
            readStreamSpy.mockRestore();
        }
    });

    it("hashes exact bytes and reconciles longer materialized stream before encryption", async () => {
        const actualBytes = makePatternBytes(5 * 1024 * 1024);
        const reportedStaleSize = 2 * 1024 * 1024;

        const providerFile = new File([actualBytes], "IMG.JPG", {
            lastModified: 1_700_000_000_000,
        });
        Object.defineProperty(providerFile, "size", {
            value: reportedStaleSize,
        });

        const hashWorker = makeHashWorker();
        const { hash, byteLength } = await computeHash(
            providerFile,
            hashWorker,
        );

        expect(byteLength).toBe(actualBytes.byteLength);
        expect(hash).toBe(sha256Hex(actualBytes));

        const fileStream = await readUploadItem(providerFile, byteLength);
        expect(fileStream.fileSize).toBe(actualBytes.byteLength);
        expect(fileStream.chunkCount).toBe(2);

        const encryptWorker = makeEncryptWorker();
        const { encryptedData } = await encryptFileStream(
            fileStream,
            "key",
            encryptWorker,
            false,
        );
        const encryptedChunks = await readAllChunks(encryptedData.stream);

        expect(encryptedChunks).toHaveLength(2);
        expect(encryptWorker.encryptedCalls[0]!.isFinal).toBe(false);
        expect(encryptWorker.encryptedCalls[1]!.isFinal).toBe(true);
        const totalEncryptedInput =
            encryptWorker.encryptedCalls[0]!.chunk.byteLength +
            encryptWorker.encryptedCalls[1]!.chunk.byteLength;
        expect(totalEncryptedInput).toBe(actualBytes.byteLength);
    });

    it("errors the encrypted stream instead of closing when stream ends before expected chunkCount", async () => {
        const shortBytes = makePatternBytes(2 * 1024 * 1024);
        const stream = new ReadableStream<Uint8Array>({
            start(controller) {
                controller.enqueue(shortBytes);
                controller.close();
            },
        });
        const encryptWorker = makeEncryptWorker();
        const { encryptedData } = await encryptFileStream(
            {
                stream,
                chunkCount: 2,
                fileSize: 5 * 1024 * 1024,
                lastModifiedMs: 1_700_000_000_000,
            },
            "key",
            encryptWorker,
            false,
        );

        await expect(readAllChunks(encryptedData.stream)).rejects.toThrow(
            "Unexpected stream state: fewer chunks than expected",
        );
    });
});
