import { lowercaseExtension } from "ente-base/file-name";

const imageMimeTypes = new Map([
    ["jpg", "image/jpeg"],
    ["jpeg", "image/jpeg"],
    ["jpe", "image/jpeg"],
    ["jfif", "image/jpeg"],
    ["png", "image/png"],
    ["webp", "image/webp"],
    ["gif", "image/gif"],
    ["bmp", "image/bmp"],
    ["avif", "image/avif"],
    ["heic", "image/heic"],
    ["heif", "image/heif"],
]);

const supportedMimeTypes = new Set(imageMimeTypes.values());

export const imageMimeType = (fileName: string) =>
    imageMimeTypes.get(lowercaseExtension(fileName) ?? "");

export const isSupportedImage = (fileName: string, mimeType?: string) =>
    imageMimeType(fileName) !== undefined ||
    supportedMimeTypes.has(mimeType ?? "");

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
    ...supportedMimeTypes,
    ...Array.from(imageMimeTypes.keys(), (extension) => `.${extension}`),
].join(",");
