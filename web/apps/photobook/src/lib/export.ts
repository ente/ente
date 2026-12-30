import type { BlackInkShape } from "ente-photobook-wasm";
import JSZip from "jszip";
import { BOOK_SIZE_MM } from "./bookFormats";
import { drawCoverTitle, usesCoverTitle } from "./coverTitle";
import { getPhotoBlob } from "./db";
import { createPdfWriter } from "./pdfx";
import { getPhotoDrawLayout } from "./photoCrop";
import {
    CAPTION_FONT_WEIGHT,
    CENTER_TEXT_FONT_WEIGHT,
    COVER_TITLE_WEIGHT,
    getBrandingLayout,
    getCaptionLayout,
    getCenterTextLayout,
    getCoverTitleLayout,
    getInterFont,
    getOutfitFont,
    getTextBlockLayout,
    PRINT_TEXT_COLOR,
    SAFE_AREA,
    TEXT_LINE_HEIGHT,
} from "./printLayout";
import { preparePrintExport, type PrintSelection } from "./printProducts";
import type { BookPage } from "./types";

const DPI = 300;
const CAPTION_OUTLINE_SCALE = 4;
const MAX_BLACK_CHANNEL = 40;
const MM_PER_INCH = 25.4;

interface RenderSize {
    widthMm: number;
    heightMm: number;
    widthPx: number;
    heightPx: number;
}

function mmToPx(mm: number): number {
    return Math.round((mm / MM_PER_INCH) * DPI);
}

function getPageRenderSize(): RenderSize {
    const sizePx = mmToPx(BOOK_SIZE_MM);
    return {
        widthMm: BOOK_SIZE_MM,
        heightMm: BOOK_SIZE_MM,
        widthPx: sizePx,
        heightPx: sizePx,
    };
}

async function loadImage(src: string): Promise<HTMLImageElement> {
    return new Promise((resolve, reject) => {
        const img = new Image();
        img.crossOrigin = "anonymous";
        img.onload = () => resolve(img);
        img.onerror = reject;
        img.src = src;
    });
}

function createPhotoUrlResolver() {
    const cache = new Map<string, string>();

    return {
        resolve: async (photoId: string): Promise<string | null> => {
            if (cache.has(photoId)) return cache.get(photoId)!;
            const blob = await getPhotoBlob(photoId);
            if (!blob) return null;
            const url = URL.createObjectURL(blob);
            cache.set(photoId, url);
            return url;
        },
        revokeAll() {
            cache.forEach((url) => URL.revokeObjectURL(url));
            cache.clear();
        },
    };
}

type CaptionInk = Partial<Record<"top" | "bottom", BlackInkShape>>;

function getPageText(
    page: BookPage,
    position: "center" | "top" | "bottom",
    isFrontCover: boolean,
) {
    if (position === "center") {
        const layout = getCenterTextLayout(page);
        if (!page.centerText || !layout) return null;
        return { ...layout, isTitle: true };
    }
    const text = position === "top" ? page.topCaption : page.bottomCaption;
    const layout = getCaptionLayout(page, position, isFrontCover);
    if (!text || !layout) return null;
    return {
        ...layout,
        lines: [text],
        lineHeight: TEXT_LINE_HEIGHT,
        isTitle: isFrontCover,
    };
}

function drawPageText(
    ctx: CanvasRenderingContext2D,
    text: NonNullable<ReturnType<typeof getPageText>>,
    color: string,
    width: number,
    height: number,
) {
    ctx.save();
    ctx.beginPath();
    ctx.rect(
        (text.x / 100) * width,
        (text.y / 100) * height,
        (text.width / 100) * width,
        (text.height / 100) * height,
    );
    ctx.clip();
    ctx.fillStyle = color;
    const fontFamily = text.isTitle ? getOutfitFont() : getInterFont();
    const fontWeight = text.isTitle
        ? CENTER_TEXT_FONT_WEIGHT
        : CAPTION_FONT_WEIGHT;
    ctx.font = `${fontWeight} ${(text.fontSize / 100) * height}px ${fontFamily}, sans-serif`;
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    const lineHeight = text.fontSize * text.lineHeight;
    const startY = text.y + (text.height - text.lines.length * lineHeight) / 2;
    text.lines.forEach((line, index) => {
        ctx.fillText(
            line,
            width / 2,
            ((startY + (index + 0.5) * lineHeight) / 100) * height,
        );
    });
    ctx.restore();
}

async function renderCaptionInk(
    page: BookPage,
    { widthMm, heightMm, widthPx, heightPx }: RenderSize,
    isBackCover: boolean,
): Promise<CaptionInk> {
    await document.fonts.ready;
    const captions: CaptionInk = {};
    for (const position of ["top", "bottom"] as const) {
        if (position === "bottom" && isBackCover) continue;
        const text = getPageText(page, position, false);
        if (!text) continue;

        const inkHeight = Math.min(text.height, text.fontSize * 3);
        const inkY = text.y + (text.height - inkHeight) / 2;
        const left = Math.floor((text.x / 100) * widthPx);
        const right = Math.ceil(((text.x + text.width) / 100) * widthPx);
        const top = Math.floor((inkY / 100) * heightPx);
        const bottom = Math.ceil(((inkY + inkHeight) / 100) * heightPx);

        const canvas = document.createElement("canvas");
        canvas.width = (right - left) * CAPTION_OUTLINE_SCALE;
        canvas.height = (bottom - top) * CAPTION_OUTLINE_SCALE;
        const { width, height } = canvas;
        const ctx = canvas.getContext("2d")!;
        ctx.scale(CAPTION_OUTLINE_SCALE, CAPTION_OUTLINE_SCALE);
        ctx.translate(-left, -top);
        drawPageText(ctx, text, "#000000", widthPx, heightPx);
        const { data } = ctx.getImageData(0, 0, width, height);
        canvas.width = 0;

        const coverage = getBlackCoverage(data);
        if (!coverage) continue;
        captions[position] = {
            coverage,
            width,
            height,
            leftMm: (left / widthPx) * widthMm,
            topMm: (top / heightPx) * heightMm,
            pixelsPerMm: (CAPTION_OUTLINE_SCALE * widthPx) / widthMm,
        };
    }
    return captions;
}

function getBlackCoverage(rgba: Uint8ClampedArray) {
    const coverage = new Uint8Array(rgba.length / 4);
    for (let i = 0; i < coverage.length; i++) {
        const offset = i * 4;
        const isColored =
            rgba[offset]! > MAX_BLACK_CHANNEL ||
            rgba[offset + 1]! > MAX_BLACK_CHANNEL ||
            rgba[offset + 2]! > MAX_BLACK_CHANNEL;
        if (isColored) return null;
        coverage[i] = rgba[offset + 3]!;
    }
    return coverage;
}

export async function renderPageToCanvas(
    page: BookPage,
    resolvePhotoUrl: (photoId: string) => Promise<string | null>,
    width: number,
    height: number,
    isBackCover = false,
    isFrontCover = false,
    captionInk: CaptionInk = {},
): Promise<HTMLCanvasElement> {
    await document.fonts.ready;
    const canvas = document.createElement("canvas");
    canvas.width = width;
    canvas.height = height;
    const ctx = canvas.getContext("2d")!;

    ctx.fillStyle = "#ffffff";
    ctx.fillRect(0, 0, width, height);

    for (const slot of page.slots) {
        if (!slot.photoId) continue;
        const url = await resolvePhotoUrl(slot.photoId);
        if (!url)
            throw new Error(
                "A photo is missing. Re-import your photos before downloading.",
            );

        try {
            const img = await loadImage(url);

            const sx = (slot.x / 100) * width;
            const sy = (slot.y / 100) * height;
            const sw = (slot.width / 100) * width;
            const sh = (slot.height / 100) * height;

            ctx.save();
            ctx.beginPath();
            ctx.rect(sx, sy, sw, sh);
            ctx.clip();

            const draw = getPhotoDrawLayout(
                slot,
                img.naturalWidth,
                img.naturalHeight,
                width,
                height,
            );
            ctx.translate(draw.x, draw.y);
            ctx.rotate((draw.rotation * Math.PI) / 180);
            ctx.drawImage(
                img,
                -draw.width / 2,
                -draw.height / 2,
                draw.width,
                draw.height,
            );
            ctx.restore();
        } catch {
            throw new Error(
                "A photo could not be rendered. Re-import your photos before downloading.",
            );
        }
    }

    if (isFrontCover && page.coverTitle && usesCoverTitle(page)) {
        await document.fonts.load(
            `${COVER_TITLE_WEIGHT} 32px ${getOutfitFont()}`,
            page.coverTitle,
        );
        drawCoverTitle(
            ctx,
            width,
            height,
            getCoverTitleLayout(page.coverTitle),
        );
    }

    for (const position of ["center", "top", "bottom"] as const) {
        if (position === "bottom" && isBackCover) continue;
        if (position !== "center" && captionInk[position]) continue;
        const text = getPageText(page, position, isFrontCover);
        if (text) drawPageText(ctx, text, PRINT_TEXT_COLOR, width, height);
    }

    if (isBackCover) {
        try {
            const logo = await loadImage("/ente-branding.svg");
            const layout = getBrandingLayout(
                logo.naturalWidth / logo.naturalHeight,
            );

            ctx.imageSmoothingEnabled = true;
            ctx.imageSmoothingQuality = "high";
            ctx.drawImage(
                logo,
                (layout.x / 100) * width,
                (layout.y / 100) * height,
                (layout.width / 100) * width,
                (layout.height / 100) * height,
            );
        } catch {
            throw new Error(
                "The back-cover logo could not be loaded. Please try downloading again.",
            );
        }
    }

    for (const block of page.textBlocks) {
        if (!block.text) continue;
        const layout = getTextBlockLayout(block);
        const bx = (layout.x / 100) * width;
        const by = (layout.y / 100) * height;
        const fontSize = height * (layout.fontSize / 100);
        const color = block.color ?? "#555555";
        const rotation = layout.rotation;

        ctx.save();
        ctx.beginPath();
        ctx.rect(
            (SAFE_AREA.x / 100) * width,
            (SAFE_AREA.y / 100) * height,
            (SAFE_AREA.width / 100) * width,
            (SAFE_AREA.height / 100) * height,
        );
        ctx.clip();
        if (rotation) {
            ctx.translate(bx, by);
            ctx.rotate((rotation * Math.PI) / 180);
            ctx.translate(-bx, -by);
        }

        ctx.fillStyle = color;
        ctx.font = `bold ${fontSize}px ${getInterFont()}, sans-serif`;
        ctx.textAlign = "left";
        ctx.textBaseline = "middle";

        const lines = layout.lines;
        const lineHeight = fontSize * TEXT_LINE_HEIGHT;
        for (let li = 0; li < lines.length; li++) {
            ctx.fillText(
                lines[li]!,
                bx + (layout.padding / 100) * width,
                by + (li + 0.5) * lineHeight,
            );
        }

        ctx.textBaseline = "alphabetic";
        ctx.restore();
    }

    return canvas;
}

export async function exportPdfX4Pages(
    inputPages: BookPage[],
    selection: PrintSelection,
    onProgress?: (pct: number) => void,
): Promise<Blob> {
    const pages = preparePrintExport(inputPages, selection);
    const pageSize = getPageRenderSize();
    const resolver = createPhotoUrlResolver();
    const writer = await createPdfWriter(pageSize);
    try {
        for (const [i, page] of pages.entries()) {
            const isFrontCover = i === 0;
            const isBackCover = i === pages.length - 1;
            const captionInk = isFrontCover
                ? {}
                : await renderCaptionInk(page, pageSize, isBackCover);
            const canvas = await renderPageToCanvas(
                page,
                resolver.resolve,
                pageSize.widthPx,
                pageSize.heightPx,
                isBackCover,
                isFrontCover,
                captionInk,
            );

            await writer.addPage(canvas, Object.values(captionInk));
            onProgress?.(Math.round(((i + 1) / pages.length) * 95));
            await new Promise<void>((resolve) => setTimeout(resolve, 0));
        }

        const pdf = await writer.finish();
        onProgress?.(100);
        return pdf;
    } finally {
        writer.dispose();
        resolver.revokeAll();
    }
}

export async function exportPngPagesZip(
    inputPages: BookPage[],
    selection: PrintSelection,
    onProgress?: (pct: number) => void,
): Promise<Blob> {
    const pages = preparePrintExport(inputPages, selection);
    const pageSize = getPageRenderSize();
    const resolver = createPhotoUrlResolver();
    try {
        const zip = new JSZip();

        for (const [i, page] of pages.entries()) {
            const canvas = await renderPageToCanvas(
                page,
                resolver.resolve,
                pageSize.widthPx,
                pageSize.heightPx,
                i === pages.length - 1,
                i === 0,
            );

            const blob = await new Promise<Blob>((resolve) =>
                canvas.toBlob((b) => resolve(b!), "image/png"),
            );

            const pageNum = String(i + 1).padStart(3, "0");
            zip.file(`page_${pageNum}.png`, blob);

            onProgress?.(Math.round(((i + 1) / pages.length) * 100));
        }

        return await zip.generateAsync({ type: "blob" });
    } finally {
        resolver.revokeAll();
    }
}
