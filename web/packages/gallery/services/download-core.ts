import { blobCache, type BlobCache } from "ente-base/blob-cache";
import {
    decryptBlobBytes,
    decryptStreamBytes,
    decryptStreamChunk,
    initChunkDecryption,
} from "ente-base/crypto";
import { namedError } from "ente-base/error";
import log from "ente-base/log";
import type { EnteFile } from "ente-media/file";
import { fileFileName } from "ente-media/file-metadata";
import { FileType } from "ente-media/file-type";
import { decodeLivePhoto } from "ente-media/live-photo";
import { detectFileTypeInfoFromChunk } from "../utils/detect-type";

export type RenderableSourceURLs =
    | {
          type: "image";
          imageURL: string;
          originalImageBlob: Blob;
          mimeType?: string;
      }
    | { type: "video"; videoURL: string }
    | {
          type: "livePhoto";
          imageURL: () => Promise<string>;
          originalImageBlob: Blob;
          videoURL: () => Promise<string>;
      };

export interface FileDownloadProgress {
    loaded: number;
    total: number | undefined;
}

export interface FileDownloadOpts {
    background?: boolean;
    onProgress?: (progress: FileDownloadProgress) => void;
}

export interface DownloadManagerTransport {
    downloadThumbnail: (file: EnteFile) => Promise<Uint8Array<ArrayBuffer>>;
    downloadFile: (
        file: EnteFile,
        opts?: FileDownloadOpts,
    ) => Promise<Response>;
    renderableImageBlob: (imageBlob: Blob, fileName: string) => Promise<Blob>;
    playableVideoURL: (
        file: EnteFile,
        videoFileName: string,
        videoBlob: Blob,
    ) => Promise<string>;
}

class DownloadManagerCore {
    private thumbnailCache: BlobCache | null | undefined;
    private thumbnailURLPromises = new Map<
        number,
        Promise<string | undefined>
    >();
    private fileURLPromises = new Map<number, Promise<string>>();
    private fileBlobPromises = new Map<number, Promise<Blob>>();
    private renderableSourceURLPromises = new Map<
        number,
        Promise<RenderableSourceURLs>
    >();

    private fileDownloadProgress = new Map<number, FileDownloadProgress>();
    private fileDownloadProgressListeners: (() => void)[] = [];

    constructor(private transport: DownloadManagerTransport) {}

    private async initThumbnailCacheIfNeeded() {
        if (this.thumbnailCache === undefined) {
            try {
                this.thumbnailCache = await blobCache("thumbs");
            } catch (e) {
                this.thumbnailCache = null;
                log.error(
                    "Failed to open thumbnail cache, will continue without it",
                    e,
                );
            }
        }
    }

    logout() {
        this.fileBlobPromises.clear();
        this.thumbnailURLPromises.clear();
        this.fileURLPromises.clear();
        this.renderableSourceURLPromises.clear();
        this.fileDownloadProgress = new Map();
        this.fileDownloadProgressListeners = [];
    }

    fileDownloadProgressSubscribe(onChange: () => void) {
        this.fileDownloadProgressListeners.push(onChange);
        return () => {
            this.fileDownloadProgressListeners =
                this.fileDownloadProgressListeners.filter((l) => l != onChange);
        };
    }

    fileDownloadProgressSnapshot(): ReadonlyMap<number, FileDownloadProgress> {
        return this.fileDownloadProgress;
    }

    private setFileDownloadProgress(
        fileID: number,
        progress: FileDownloadProgress | undefined,
    ) {
        const next = new Map(this.fileDownloadProgress);
        if (progress) {
            next.set(fileID, progress);
        } else if (!next.delete(fileID)) {
            return;
        }
        this.fileDownloadProgress = next;
        this.fileDownloadProgressListeners.forEach((listener) => {
            try {
                listener();
            } catch (e) {
                log.error("Failed to notify download progress listener", e);
            }
        });
    }

    // Returned object URLs are cache-owned; callers must not revoke them.
    async renderableThumbnailURL(
        file: EnteFile,
        cachedOnly = false,
    ): Promise<string | undefined> {
        if (!this.thumbnailURLPromises.has(file.id)) {
            const url = this.thumbnailData(file, cachedOnly).then((data) =>
                data ? URL.createObjectURL(new Blob([data])) : undefined,
            );
            this.thumbnailURLPromises.set(file.id, url);
        }

        let thumb: string | undefined;
        try {
            thumb = await this.thumbnailURLPromises.get(file.id);
        } catch (e) {
            // Do not cache a failed promise; follow-up calls should retry.
            this.thumbnailURLPromises.delete(file.id);
            throw e;
        }

        if (cachedOnly) return thumb;

        if (!thumb) {
            this.thumbnailURLPromises.delete(file.id);
            thumb = await this.renderableThumbnailURL(file);
        }
        return thumb;
    }

    async thumbnailData(
        file: EnteFile,
        cachedOnly = false,
    ): Promise<Uint8Array<ArrayBuffer> | undefined> {
        await this.initThumbnailCacheIfNeeded();

        const key = file.id.toString();
        const cached = await this.thumbnailCache?.get(key);
        if (cached) return new Uint8Array(await cached.arrayBuffer());
        if (cachedOnly) return undefined;

        const thumb = await this.downloadThumbnail(file);
        await this.thumbnailCache?.put(key, new Blob([thumb]));
        return thumb;
    }

    private downloadThumbnail = async (file: EnteFile) => {
        const encryptedData = await wrapErrors(() =>
            this.transport.downloadThumbnail(file),
        );
        const decryptionHeader = file.thumbnail.decryptionHeader;
        return decryptBlobBytes({ encryptedData, decryptionHeader }, file.key);
    };

    renderableSourceURLs = async (
        file: EnteFile,
    ): Promise<RenderableSourceURLs> => {
        let promise = this.renderableSourceURLPromises.get(file.id);
        if (!promise) {
            promise = createRenderableSourceURLs(
                file,
                this.fileURLDownloadAndCacheIfNeeded(file),
                this.transport,
            );
            this.renderableSourceURLPromises.set(file.id, promise);
        }

        try {
            return await promise;
        } catch (e) {
            log.error("Failed to obtain renderableSourceURLs", e);
            if (this.renderableSourceURLPromises.get(file.id) === promise)
                this.renderableSourceURLPromises.delete(file.id);
            throw e;
        }
    };

    async fileBlob(file: EnteFile, opts?: FileDownloadOpts) {
        const onProgress = opts?.onProgress;
        if (!onProgress) return this.downloadBlob(file, opts);

        let latest: FileDownloadProgress | undefined;
        const report = (progress: FileDownloadProgress) => {
            latest = progress;
            try {
                onProgress(progress);
            } catch (e) {
                log.error("Failed to notify save progress listener", e);
            }
        };
        const unsubscribe = this.fileDownloadProgressSubscribe(() => {
            const progress = this.fileDownloadProgress.get(file.id);
            if (progress && progress !== latest) report(progress);
        });
        try {
            const current = this.fileDownloadProgress.get(file.id);
            if (current) report(current);
            const blob = await this.downloadBlob(file, {
                ...opts,
                onProgress: report,
            });
            if (!latest) report({ loaded: blob.size, total: blob.size });
            return blob;
        } finally {
            unsubscribe();
        }
    }

    private async downloadBlob(file: EnteFile, opts?: FileDownloadOpts) {
        const download = () =>
            opts?.background
                ? this.downloadFile(file, opts, opts.onProgress).then(
                      (stream) => this.blobWithInferredType(file, stream),
                  )
                : this.sharedFileBlob(file, opts);
        const cachedURL = this.fileURLPromises.get(file.id);
        if (cachedURL) {
            try {
                let response: Response;
                try {
                    response = await fetch(await cachedURL);
                } catch {
                    if (this.fileURLPromises.get(file.id) === cachedURL)
                        this.fileURLPromises.delete(file.id);
                    // Match fileStream's cache fallback, before the blob retry below.
                    return await download();
                }
                return await this.blobWithInferredType(file, response.body);
            } catch {
                // Preserve fileBlob's existing retry after a failed cache fallback.
                if (this.fileURLPromises.get(file.id) === cachedURL)
                    this.fileURLPromises.delete(file.id);
            }
        }
        return download();
    }

    private sharedFileBlob(file: EnteFile, opts?: FileDownloadOpts) {
        const existing = this.fileBlobPromises.get(file.id);
        if (existing) return existing;

        const isCurrent = () => this.fileBlobPromises.get(file.id) === promise;
        // Defer starting work until the promise is registered for other consumers.
        const promise = Promise.resolve()
            .then(() =>
                this.downloadFile(file, opts, (progress) => {
                    if (isCurrent())
                        this.setFileDownloadProgress(file.id, progress);
                }),
            )
            .then((stream) => this.blobWithInferredType(file, stream))
            .finally(() => {
                if (isCurrent()) {
                    this.fileBlobPromises.delete(file.id);
                    this.setFileDownloadProgress(file.id, undefined);
                }
            });
        this.fileBlobPromises.set(file.id, promise);
        return promise;
    }

    async fileStream(
        file: EnteFile,
        opts?: FileDownloadOpts,
    ): Promise<ReadableStream<Uint8Array> | null> {
        const cachedURL = this.fileURLPromises.get(file.id);
        if (cachedURL) {
            try {
                const url = await cachedURL;
                const res = await fetch(url);
                const size = Number(res.headers.get("Content-Length"));
                if (size > 0) opts?.onProgress?.({ loaded: size, total: size });
                return res.body;
            } catch (e) {
                log.warn("Failed to use cached object URL", e);
                if (this.fileURLPromises.get(file.id) === cachedURL)
                    this.fileURLPromises.delete(file.id);
            }
        }

        return this.downloadFile(file, opts, opts?.onProgress);
    }

    private async fileURLDownloadAndCacheIfNeeded(file: EnteFile) {
        const cachedURL = this.fileURLPromises.get(file.id);
        if (cachedURL) return cachedURL;

        const url = this.sharedFileBlob(file).then((blob) =>
            URL.createObjectURL(blob),
        );
        this.fileURLPromises.set(file.id, url);

        try {
            return await url;
        } catch (e) {
            if (this.fileURLPromises.get(file.id) === url)
                this.fileURLPromises.delete(file.id);
            throw e;
        }
    }

    private async downloadFile(
        file: EnteFile,
        opts?: FileDownloadOpts,
        onProgress: (progress: FileDownloadProgress) => void = () => undefined,
    ): Promise<ReadableStream<Uint8Array> | null> {
        log.info(`download attempted for file id ${file.id}`);

        const res = await wrapErrors(() =>
            this.transport.downloadFile(file, opts),
        );
        const total =
            parseInt(res.headers.get("Content-Length") ?? "") ||
            file.info?.fileSize ||
            undefined;
        let loaded = 0;

        if (
            file.metadata.fileType == FileType.image ||
            file.metadata.fileType == FileType.livePhoto
        ) {
            const encryptedData = await wrapErrors(async () => {
                if (!res.body) return new Uint8Array(await res.arrayBuffer());
                const body = res.body.pipeThrough(
                    new TransformStream<Uint8Array, Uint8Array>({
                        transform: (chunk, controller) => {
                            loaded += chunk.byteLength;
                            onProgress({ loaded, total });
                            controller.enqueue(chunk);
                        },
                    }),
                );
                const data = new Uint8Array(
                    await new Response(body).arrayBuffer(),
                );
                onProgress({ loaded, total: loaded });
                return data;
            });
            const decrypted = await decryptStreamBytes(
                { encryptedData, decryptionHeader: file.file.decryptionHeader },
                file.key,
            );
            return new Response(decrypted).body;
        }

        const body = res.body;
        if (!body) throw new Error("Missing final encrypted chunk");
        const reader = body.getReader();
        const failDecryption = (error: unknown): never => {
            void reader.cancel(error).catch(() => undefined);
            log.error(
                `Failed to decrypt file ${file.id} after reading ${loaded} bytes`,
                error,
            );
            throw error;
        };
        const { pullState, decryptionChunkSize } = await initChunkDecryption(
            file.file.decryptionHeader,
            file.key,
        ).catch(failDecryption);
        let leftoverBytes: Uint8Array = new Uint8Array();
        let cancelled = false;
        const isCancelled = () => cancelled;

        return new ReadableStream({
            pull: async (controller) => {
                // Each pull must enqueue or close before returning.
                let didEnqueue = false;
                do {
                    const { done, value } = await wrapErrors(() =>
                        reader.read(),
                    );
                    if (isCancelled()) return;

                    let data: Uint8Array;
                    if (done) {
                        onProgress({ loaded, total: loaded });
                        data = leftoverBytes;
                    } else {
                        loaded += value.length;
                        onProgress({ loaded, total });

                        data = new Uint8Array(
                            leftoverBytes.length + value.length,
                        );
                        data.set(new Uint8Array(leftoverBytes), 0);
                        data.set(new Uint8Array(value), leftoverBytes.length);
                    }

                    // A network read can contain several encrypted chunks.
                    while (data.length > decryptionChunkSize) {
                        const decryptedData = await decryptStreamChunk(
                            data.slice(0, decryptionChunkSize),
                            pullState,
                            false,
                        ).catch(failDecryption);
                        if (isCancelled()) return;
                        controller.enqueue(decryptedData);
                        didEnqueue = true;
                        data = data.slice(decryptionChunkSize);
                    }

                    if (done) {
                        // Only EOF proves that a short remainder is the final chunk.
                        if (!data.length)
                            throw new Error("Missing final encrypted chunk");
                        const decryptedData = await decryptStreamChunk(
                            data,
                            pullState,
                            true,
                        ).catch(failDecryption);
                        if (isCancelled()) return;
                        controller.enqueue(decryptedData);
                        didEnqueue = true;
                        controller.close();
                    } else {
                        leftoverBytes = data;
                    }
                } while (!didEnqueue);
            },
            cancel: (reason: unknown) => {
                cancelled = true;
                return reader.cancel(reason);
            },
        });
    }

    private async blobWithInferredType(
        file: EnteFile,
        stream: ReadableStream<Uint8Array> | null,
    ) {
        const reader = stream?.getReader();
        let readError: unknown;
        let hasReadError: boolean | undefined;
        let cancelled = false;
        let blob: Blob;
        try {
            let body: ReadableStream<Uint8Array> | null = null;
            if (reader) {
                body = new ReadableStream<Uint8Array>({
                    async pull(controller) {
                        let result: ReadableStreamReadResult<Uint8Array>;
                        try {
                            result = await reader.read();
                        } catch (e) {
                            if (!cancelled) {
                                readError = e;
                                hasReadError = true;
                            }
                            throw e;
                        }
                        if (cancelled) return;
                        if (result.done) controller.close();
                        else controller.enqueue(result.value);
                    },
                    cancel(reason: unknown) {
                        if (cancelled) return;
                        cancelled = true;
                        return reader.cancel(reason);
                    },
                });
            }
            blob = await new Response(body).blob();
        } catch (e) {
            if (hasReadError) throw readError;
            cancelled = true;
            await reader?.cancel(e).catch(() => undefined);
            log.error("Failed to create file blob", e);
            throw namedError(
                "blob_creation_failed",
                "Failed to create file blob",
                { cause: e },
            );
        } finally {
            cancelled = true;
            reader?.releaseLock();
        }
        if (blob.type) return blob;

        try {
            const { mimeType } = await detectFileTypeInfoFromChunk(
                async () =>
                    new Uint8Array(await blob.slice(0, 4100).arrayBuffer()),
                fileFileName(file),
                blob.size,
            );
            return mimeType ? blob.slice(0, blob.size, mimeType) : blob;
        } catch {
            return blob;
        }
    }
}

export const createDownloadManager = (transport: DownloadManagerTransport) =>
    new DownloadManagerCore(transport);

export class NetworkDownloadError extends Error {
    error: unknown;

    constructor(e: unknown) {
        super(
            `NetworkDownloadError: ${e instanceof Error ? e.message : String(e)}`,
        );

        Error.captureStackTrace?.(this, NetworkDownloadError);

        this.error = e;
    }
}

export const isNetworkDownloadError = (e: unknown) =>
    e instanceof NetworkDownloadError;

const wrapErrors = <T>(op: () => Promise<T>) =>
    op().catch((e: unknown) => {
        throw new NetworkDownloadError(e);
    });

const createRenderableSourceURLs = async (
    file: EnteFile,
    originalFileURLPromise: Promise<string>,
    {
        playableVideoURL,
        renderableImageBlob,
    }: Pick<
        DownloadManagerTransport,
        "playableVideoURL" | "renderableImageBlob"
    >,
): Promise<RenderableSourceURLs> => {
    const originalFileURL = await originalFileURLPromise;
    const fileBlob = await fetch(originalFileURL).then((res) => res.blob());
    const fileName = fileFileName(file);
    const fileType = file.metadata.fileType;

    switch (fileType) {
        case FileType.image: {
            const convertedBlob = await renderableImageBlob(fileBlob, fileName);
            const imageURL =
                convertedBlob === fileBlob
                    ? originalFileURL
                    : URL.createObjectURL(convertedBlob);
            const originalImageBlob = fileBlob;
            const mimeType = convertedBlob.type;
            return { type: "image", imageURL, originalImageBlob, mimeType };
        }

        case FileType.livePhoto: {
            const livePhoto = await decodeLivePhoto(fileName, fileBlob);
            const originalImageBlob = new Blob([livePhoto.imageData]);

            const imageURL = async () =>
                URL.createObjectURL(
                    await renderableImageBlob(
                        originalImageBlob,
                        livePhoto.imageFileName,
                    ),
                );

            const videoURL = () =>
                playableVideoURL(
                    file,
                    livePhoto.videoFileName,
                    new Blob([livePhoto.videoData]),
                );

            return { type: "livePhoto", imageURL, originalImageBlob, videoURL };
        }

        case FileType.video: {
            const videoURL = await playableVideoURL(file, fileName, fileBlob);
            return { type: "video", videoURL };
        }

        default: {
            throw new Error(`Unsupported file type ${fileType}`);
        }
    }
};
