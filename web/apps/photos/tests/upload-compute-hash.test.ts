import { computeHash } from "ente-gallery/services/upload/upload-service";
import * as nativeStream from "ente-gallery/utils/native-stream";
import { describe, expect, it, vi } from "vitest";

describe("computeHash", () => {
    it("hashes the full stream even when Content-Length is stale across a 4MB boundary", async () => {
        // Simulate a macOS FileProvider file whose initial stat was 5 MB (2 chunks)
        // but materialized to 2 MB (1 chunk) when read.
        const actualBytes = new Uint8Array(2 * 1024 * 1024).fill(42);
        const body = new ReadableStream<Uint8Array>({
            start(controller) {
                controller.enqueue(actualBytes);
                controller.close();
            },
        });

        const readStreamSpy = vi
            .spyOn(nativeStream, "readStream")
            .mockResolvedValue({
                response: new Response(body),
                size: 5 * 1024 * 1024,
                lastModifiedMs: 1_700_000_000_000,
            });

        const prevElectron = globalThis.electron;
        globalThis.electron = {} as typeof globalThis.electron;

        try {
            let totalHashedBytes = 0;
            const worker = {
                chunkHashInit: vi.fn().mockResolvedValue("state"),
                chunkHashUpdate: vi
                    .fn()
                    .mockImplementation(
                        (_state: unknown, chunk: Uint8Array) => {
                            totalHashedBytes += chunk.byteLength;
                            return Promise.resolve();
                        },
                    ),
                chunkHashFinal: vi.fn().mockResolvedValue("hash-value"),
            };

            const hash = await computeHash("/fake/provider/IMG.JPG", worker);

            expect(hash).toBe("hash-value");
            expect(totalHashedBytes).toBe(actualBytes.byteLength);
            expect(worker.chunkHashUpdate).toHaveBeenCalledTimes(1);
        } finally {
            globalThis.electron = prevElectron;
            readStreamSpy.mockRestore();
        }
    });
});
