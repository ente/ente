import type {
    BookPage,
    Photo as LayoutPhoto,
    PageMargin,
} from "ente-photobook/types";
import type { EnteCredentials } from "./ente/types";
import type { PrintSelection } from "./printProducts";
export type { BookPage, PhotoSlot, TextBlock } from "ente-photobook/types";

type PhotoSource = "local" | "ente";
export type PhotoOriginalStatus = "pending" | "ready" | "failed";
type EnteOriginalMediaKind = "image" | "live-photo";

export interface EntePhotoOriginalData extends Omit<
    EnteCredentials,
    "photobookExpiresAt"
> {
    enteFileId: number;
    mediaKind: EnteOriginalMediaKind;
    fileKey: string;
    fileDecryptionHeader: string;
}

export interface Photo extends LayoutPhoto {
    source?: PhotoSource;
    originalStatus?: PhotoOriginalStatus;
    originalError?: string;
    enteOriginal?: EntePhotoOriginalData;
    thumbnailUrl?: string;
    fullUrl?: string;
}

export interface BookState {
    draftID?: string;
    albumAccessExpiresAt?: number;
    title?: string;
    pages: BookPage[];
    photosPerPage?: PhotosPerPage;
    defaultPageMargin?: PageMargin;
    currentSpreadIndex: number;
    printSelection?: PrintSelection;
}

export type PhotosPerPage = "auto" | 1 | 2 | 3 | 4;

export type AppView = "start" | "edit" | "results";
