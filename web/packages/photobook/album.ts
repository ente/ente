import type { EnteFile } from "ente-media/file";
import { fileCreationTime, fileFileName } from "ente-media/file-metadata";
import { albumEntry, orderedIndices, type LayoutPhoto } from "./layoutWasm";

export function albumPhoto(file: EnteFile, skippedPhotos?: string[]) {
    const fileName = fileFileName(file);
    const entry = albumEntry(
        file.id,
        file.metadata.fileType,
        fileName,
        fileCreationTime(file),
        file.pubMagicMetadata?.data.w,
        file.pubMagicMetadata?.data.h,
    );
    if (entry.kind === "unsupported-image") skippedPhotos?.push(fileName);
    if (!("layout" in entry)) return;
    return {
        ...entry.layout,
        enteFileId: file.id,
        mediaKind: entry.kind,
        fileName,
    };
}

export const orderedAlbumPhotos = <T extends LayoutPhoto>(photos: T[]) =>
    Array.from(orderedIndices(photos), (index) => photos[index]!);
