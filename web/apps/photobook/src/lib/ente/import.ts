import { imageMimeType } from "@/lib/imageFormats";
import type { EntePhotoOriginalData } from "@/lib/types";
import {
    decryptBlobBytes,
    decryptBox,
    decryptStreamBytes,
} from "ente-base/crypto";
import { ensureOk, isHTTP401Error, publicRequestHeaders } from "ente-base/http";
import { getKVS, setKV } from "ente-base/kv";
import log from "ente-base/log";
import { apiOrigin, apiURL, customAPIOrigin } from "ente-base/origins";
import {
    decryptRemoteFile,
    FileDiffResponse,
    type RemoteEnteFile,
} from "ente-media/file";
import { decodeLivePhoto } from "ente-media/live-photo";
import {
    downloadPublicCollectionFile,
    getPublicCollectionDiff,
    getPublicCollectionInfo,
    verifyPublicCollectionPassword,
} from "ente-media/public-albums";
import { albumPhoto, orderedAlbumPhotos } from "ente-photobook/album";
import { z } from "zod";
import { AlbumImportBlockedError } from "./import-error";
import type {
    AlbumSource,
    EnteAlbum,
    EnteCredentials,
    EnteFileDescriptor,
    PhotosHandoff,
} from "./types";
import { parseEnteAlbumUrl } from "./url";

const photobookAlbumsOrigin = "https://photobook-albums.ente.com";

const photobookHeaders = (accessToken: string) => ({
    ...publicRequestHeaders(),
    "X-Auth-Access-Token": accessToken,
});

const photosAccess = z.object({
    accessToken: z.string(),
    expiresAt: z.number(),
    encryptedKey: z.string(),
    keyDecryptionNonce: z.string(),
});

async function redeemPhotosImport({ code, key }: PhotosHandoff) {
    const res = await fetch(await apiURL("/photobook/redeem"), {
        method: "POST",
        headers: publicRequestHeaders(),
        body: JSON.stringify({ code }),
    });
    ensureOk(res);
    const { accessToken, expiresAt, encryptedKey, keyDecryptionNonce } =
        photosAccess.parse(await res.json());
    const collectionKey = await decryptBox(
        { encryptedData: encryptedKey, nonce: keyDecryptionNonce },
        key,
    );
    return {
        credentials: {
            accessToken,
            photobookExpiresAt: Math.floor(expiresAt / 1000),
            downloadOrigin: (await customAPIOrigin()) ?? photobookAlbumsOrigin,
        },
        collectionKey,
    };
}

export async function openEnteAlbum(
    source: AlbumSource,
    requestPassword: (error?: string) => Promise<string | null>,
): Promise<EnteAlbum> {
    if (typeof source !== "string")
        return "code" in source ? redeemPhotosImport(source) : source;

    let parsed;
    try {
        parsed = parseEnteAlbumUrl(source);
    } catch (error) {
        throw new AlbumImportBlockedError(
            error instanceof Error
                ? error.message
                : "This album link is invalid.",
        );
    }
    const { collectionKey, ...parsedCredentials } = parsed;
    const deviceTokenKey = `public-collection-link-device-token:${await apiOrigin()}:${parsedCredentials.accessToken}`;
    const credentials: EnteCredentials = {
        ...parsedCredentials,
        linkDeviceToken: await getKVS(deviceTokenKey),
        downloadOrigin:
            (await customAPIOrigin()) ?? "https://public-albums.ente.com",
    };
    const info = await getPublicCollectionInfo(credentials);
    if (info.linkDeviceToken) {
        credentials.linkDeviceToken = info.linkDeviceToken;
        await setKV(deviceTokenKey, credentials.linkDeviceToken);
    }
    const publicURL = info.collection.publicURLs[0];
    if (!publicURL)
        throw new AlbumImportBlockedError(
            "This album no longer has an active public link.",
        );
    if (!publicURL.enableDownload)
        throw new Error(
            "Downloads are disabled for this album. Enable downloads in the album's sharing settings, then try again.",
        );
    if (publicURL.passwordEnabled) {
        let passwordError: string | undefined;
        while (true) {
            const password = await requestPassword(passwordError);
            if (password === null)
                throw Object.assign(new Error("Album import cancelled."), {
                    cancelled: true,
                });
            try {
                credentials.accessTokenJWT =
                    await verifyPublicCollectionPassword(
                        credentials,
                        publicURL,
                        password,
                    );
                break;
            } catch (error) {
                if (!isHTTP401Error(error)) throw error;
                passwordError = "That password is incorrect.";
            }
        }
    }
    return { credentials, collectionKey };
}

async function getPhotobookDiff(accessToken: string, sinceTime: number) {
    const res = await fetch(await apiURL("/photobook/diff", { sinceTime }), {
        headers: photobookHeaders(accessToken),
    });
    ensureOk(res);
    return FileDiffResponse.parse(await res.json());
}

export async function listAlbumPhotos({
    credentials,
    collectionKey,
}: EnteAlbum) {
    const remote = new Map<number, RemoteEnteFile>();
    let sinceTime = 0;
    while (true) {
        const { diff, hasMore } =
            credentials.photobookExpiresAt === undefined
                ? await getPublicCollectionDiff(credentials, sinceTime)
                : await getPhotobookDiff(credentials.accessToken, sinceTime);
        for (const file of diff) {
            sinceTime = Math.max(sinceTime, file.updationTime);
            if (file.isDeleted) remote.delete(file.id);
            else remote.set(file.id, file);
        }
        if (!hasMore || !diff.length) break;
    }
    const files: EnteFileDescriptor[] = [];
    const skippedPhotos: string[] = [];
    let unreadableCount = 0;
    const pending = remote.values();
    await Promise.all(
        Array.from({ length: Math.min(6, remote.size) }, async () => {
            for (const file of pending) {
                try {
                    const decrypted = await decryptRemoteFile(
                        file,
                        collectionKey,
                    );
                    const photo = albumPhoto(decrypted, skippedPhotos);
                    if (!photo) continue;
                    files.push({
                        ...photo,
                        fileKey: decrypted.key,
                        thumbnailDecryptionHeader:
                            decrypted.thumbnail.decryptionHeader,
                        fileDecryptionHeader: decrypted.file.decryptionHeader,
                        fileSize: decrypted.info?.fileSize,
                    });
                } catch (error) {
                    unreadableCount++;
                    log.warn(`Failed to decrypt album photo ${file.id}`, error);
                }
            }
        }),
    );
    return { files: orderedAlbumPhotos(files), skippedPhotos, unreadableCount };
}

async function downloadAlbumFile(
    credentials: EnteCredentials,
    fileID: number,
    thumbnail: boolean,
) {
    const { photobookExpiresAt, accessToken, downloadOrigin } = credentials;
    if (photobookExpiresAt === undefined)
        return downloadPublicCollectionFile(
            credentials,
            fileID,
            thumbnail,
            downloadOrigin,
        );
    if (Date.now() >= photobookExpiresAt)
        throw new AlbumImportBlockedError("This album is no longer available.");

    const headers = photobookHeaders(accessToken);
    let res: Response;
    if (downloadOrigin === photobookAlbumsOrigin) {
        const path = thumbnail ? "preview" : "download";
        res = await fetch(`${downloadOrigin}/${path}/?fileID=${fileID}`, {
            headers,
        });
    } else {
        const path = thumbnail ? "thumbnail" : "download";
        const signed = await fetch(
            `${downloadOrigin}/photobook/files/${path}/v3/${fileID}`,
            { headers },
        );
        ensureOk(signed);
        const { url } = z
            .object({ url: z.string() })
            .parse(await signed.json());
        res = await fetch(url);
    }
    ensureOk(res);
    return new Uint8Array(await res.arrayBuffer());
}

export async function fetchAndDecryptThumbnail(
    credentials: EnteCredentials,
    file: EnteFileDescriptor,
): Promise<Blob> {
    const encryptedData = await downloadAlbumFile(
        credentials,
        file.enteFileId,
        true,
    );
    const bytes = await decryptBlobBytes(
        { encryptedData, decryptionHeader: file.thumbnailDecryptionHeader },
        file.fileKey,
    );
    return new Blob([bytes], { type: "image/jpeg" });
}

export async function fetchAndDecryptOriginal(
    original: EntePhotoOriginalData,
    fileName: string,
    photobookExpiresAt?: number,
) {
    const {
        enteFileId,
        fileKey,
        fileDecryptionHeader,
        mediaKind,
        ...credentials
    } = original;
    const encryptedData = await downloadAlbumFile(
        { ...credentials, photobookExpiresAt },
        enteFileId,
        false,
    );
    const bytes = await decryptStreamBytes(
        { encryptedData, decryptionHeader: fileDecryptionHeader },
        fileKey,
    );
    const blob = new Blob([bytes], { type: imageMimeType(fileName) });
    if (mediaKind === "image") return { blob, fileName };
    const { imageData, imageFileName } = await decodeLivePhoto(fileName, blob);
    return {
        blob: new Blob([imageData], { type: imageMimeType(imageFileName) }),
        fileName: imageFileName,
    };
}
