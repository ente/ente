import type { PublicAlbumsCredentials } from "ente-base/http";

export interface EnteCredentials extends PublicAlbumsCredentials {
    downloadOrigin: string;
    photobookExpiresAt?: number;
}

export type AlbumSource = string | PhotosHandoff | EnteAlbum;

export interface EnteAlbum {
    credentials: EnteCredentials;
    collectionKey: string;
}

export interface PhotosHandoff {
    code: string;
    key: string;
}

export interface EnteFileDescriptor {
    enteFileId: number;
    fileKey: string;
    mediaKind: "image" | "live-photo";
    thumbnailDecryptionHeader: string;
    fileDecryptionHeader: string;
    fileName: string;
    dateTaken: number;
    width: number;
    height: number;
    fileSize?: number;
}
