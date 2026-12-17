import { format } from "./bookFormats";
import { isSupportedImage as supportsImage } from "./layoutWasm";

export { imageMimeType } from "./layoutWasm";

export const isSupportedImage = (fileName: string, mimeType = "") =>
    supportsImage(fileName, mimeType);

export function splitImageFiles(files: File[]) {
    const supported: File[] = [];
    const unsupported: string[] = [];
    for (const file of files) {
        if (isSupportedImage(file.name, file.type)) supported.push(file);
        else unsupported.push(file.name);
    }
    return { supported, unsupported };
}

export const imageFileAccept = [
    ...new Set(format.imageFormats.map(([, mime]) => mime)),
    ...format.imageFormats.map(([ext]) => `.${ext}`),
].join(",");
