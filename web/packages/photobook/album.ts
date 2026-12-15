import type { EnteFile } from "ente-media/file";
import { fileCreationTime, fileFileName } from "ente-media/file-metadata";
import { FileType } from "ente-media/file-type";
import { orderedIndices, type LayoutPhoto } from "ente-photobook-layout-wasm";
import { isSupportedImage } from "./imageFormats";

export function albumPhoto(file: EnteFile, skippedPhotos?: string[]) {
    const kind = file.metadata.fileType;
    if (kind !== FileType.image && kind !== FileType.livePhoto) return;
    const fileName = fileFileName(file);
    if (kind === FileType.image && !isSupportedImage(fileName)) {
        skippedPhotos?.push(fileName);
        return;
    }
    return {
        enteFileId: file.id,
        mediaKind: kind === FileType.image ? "image" : "live-photo",
        fileName,
        dateTaken: Math.round(fileCreationTime(file) / 1000),
        width: file.pubMagicMetadata?.data.w ?? 0,
        height: file.pubMagicMetadata?.data.h ?? 0,
    } as const;
}

export const orderedAlbumPhotos = <T extends LayoutPhoto>(photos: T[]) =>
    Array.from(orderedIndices(photos), (index) => photos[index]!);
