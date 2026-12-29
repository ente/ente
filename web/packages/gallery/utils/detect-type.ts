import { isNamedError, namedError } from "ente-base/error";
import { lowercaseExtension } from "ente-base/file-name";
import {
    FileType,
    KnownFileTypeInfos,
    KnownNonMediaFileExtensions,
    type FileTypeInfo,
} from "ente-media/file-type";
import { needsJPEGConversion } from "ente-media/formats";
import { potentialFileTypeFromExtension } from "ente-media/live-photo";
import { fileTypeFromBuffer } from "file-type";

export const detectFileTypeInfo = async (file: File): Promise<FileTypeInfo> =>
    detectFileTypeInfoFromChunk(
        () => readInitialChunkOfFile(file),
        file.name,
        file.size,
    );

export const detectFileTypeInfoFromChunk = async (
    readInitialChunk: () => Promise<Uint8Array | undefined>,
    fileNameOrPath: string,
    fileSize?: number,
): Promise<FileTypeInfo> => {
    try {
        const chunk = await readInitialChunk();
        // Only an empty file has no initial chunk.
        if (!chunk && fileSize !== 0)
            throw Error("Could not read the file's contents");

        const typeResult = await detectFileTypeFromBuffer(
            chunk ?? new Uint8Array(),
            fileNameOrPath,
            fileSize,
        );

        const mimeType = typeResult.mime;

        let fileType: FileType;
        if (mimeType.startsWith("image/")) {
            fileType = FileType.image;
        } else if (mimeType.startsWith("video/")) {
            fileType = FileType.video;
        } else {
            throw fileTypeNotSupportedError(
                `Unsupported file format (MIME type ${mimeType})`,
            );
        }

        return { fileType, extension: typeResult.ext, mimeType };
    } catch (e) {
        const extension = lowercaseExtension(fileNameOrPath);
        const known = KnownFileTypeInfos.find((f) => f.extension == extension);
        if (known) return known;

        if (extension && KnownNonMediaFileExtensions.includes(extension)) {
            throw fileTypeNotSupportedError(
                `Unsupported file format (extension ${extension})`,
                { cause: e },
            );
        }

        throw e;
    }
};

export const isFileTypeNotSupportedError = (e: unknown) =>
    isNamedError(e, "file_type_not_supported");

const fileTypeNotSupportedError = (message: string, options?: ErrorOptions) =>
    namedError("file_type_not_supported", message, options);

const readInitialChunkOfFile = async (file: File) => {
    const chunkSizeForTypeDetection = 4100;
    const chunk = file.slice(0, chunkSizeForTypeDetection);
    return new Uint8Array(await chunk.arrayBuffer());
};

const detectFileTypeFromBuffer = async (
    buffer: Uint8Array,
    fileNameOrPath: string,
    fileSize?: number,
) => {
    const result = await fileTypeFromBuffer(buffer);
    if (result) return result;

    if (
        fileSize !== undefined &&
        hasTIFFDirectoryBeyondChunk(buffer, fileSize)
    ) {
        const extension = lowercaseExtension(fileNameOrPath);
        if (extension == "dng")
            return { ext: "dng", mime: "image/x-adobe-dng" };
        if (extension == "tif" || extension == "tiff")
            return { ext: "tif", mime: "image/tiff" };
    }

    const message = "Could not deduce file type from the file's contents";
    // Watched folders permanently ignore unsupported files, so keep damaged or
    // partially written media as a failure that can be retried.
    throw hasMediaExtension(fileNameOrPath)
        ? Error(message)
        : fileTypeNotSupportedError(message);
};

const hasMediaExtension = (fileNameOrPath: string) => {
    const extension = lowercaseExtension(fileNameOrPath) ?? "";
    return (
        potentialFileTypeFromExtension(fileNameOrPath) !== undefined ||
        needsJPEGConversion(extension) ||
        otherMediaExtensions.includes(extension)
    );
};

// Media extensions that are not in the live photo or JPEG conversion lists.
//
// "ts" is left out since it is far more likely to be TypeScript than a video.
const otherMediaExtensions = [
    "apng",
    "avif",
    "heics",
    "heifs",
    "ico",
    "j2k",
    "jfif",
    "jpe",
    "jpf",
    "jpm",
    "jpx",
    "jxl",
    "jxr",
    "svg",
    "3fr",
    "dcr",
    "erf",
    "iiq",
    "kdc",
    "mrw",
    "raw",
    "rwl",
    "sr2",
    "srf",
    "x3f",
    "asf",
    "divx",
    "f4v",
    "m2t",
    "m2ts",
    "m2v",
    "mj2",
    "mpe",
    "mpeg",
    "mts",
    "mxf",
    "ogm",
    "qt",
    "rm",
    "rmvb",
    "vob",
];

const hasTIFFDirectoryBeyondChunk = (buffer: Uint8Array, fileSize: number) => {
    if (buffer.length < 8) return false;
    const view = new DataView(
        buffer.buffer,
        buffer.byteOffset,
        buffer.byteLength,
    );
    const signature = view.getUint32(0);
    const littleEndian = signature == 0x49492a00;
    if (!littleEndian && signature != 0x4d4d002a) return false;
    const offset = view.getUint32(4, littleEndian);
    if (offset < 8) return false;

    const entriesStart = offset + 2;
    const minimumEntryCount =
        entriesStart <= buffer.length
            ? view.getUint16(offset, littleEndian)
            : 1;
    const directoryEnd = entriesStart + 12 * minimumEntryCount + 4;
    return directoryEnd > buffer.length && directoryEnd <= fileSize;
};
