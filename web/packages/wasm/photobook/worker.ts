import { expose, transfer } from "comlink";
import { ensureArrayBufferBacked } from "ente-utils/bytes";
import type { PdfX4Writer } from "./pkg/ente_photobook_wasm";

export interface BlackInkShape {
    coverage: Uint8Array<ArrayBuffer>;
    width: number;
    height: number;
    leftMm: number;
    topMm: number;
    pixelsPerMm: number;
}

export class PhotobookWorker {
    private writer: PdfX4Writer | undefined;

    async initialize(
        profile: Uint8Array,
        widthMm: number,
        heightMm: number,
        createdAt: number,
    ) {
        const { PdfX4Writer } = await import("./pkg/ente_photobook_wasm");
        this.writer = new PdfX4Writer(
            profile,
            "FOGRA39",
            widthMm,
            heightMm,
            createdAt,
        );
    }

    async addPage(
        pixels: Uint8Array,
        width: number,
        height: number,
        blackInk: BlackInkShape[],
    ) {
        const wasm = await import("./pkg/ente_photobook_wasm");
        const shapes = blackInk.map(
            (shape) =>
                new wasm.BlackInkShape(
                    shape.coverage,
                    shape.width,
                    shape.height,
                    shape.leftMm,
                    shape.topMm,
                    shape.pixelsPerMm,
                ),
        );
        const chunk = ensureArrayBufferBacked(
            this.writer!.addPage(pixels, width, height, shapes),
        );
        return transfer(chunk, [chunk.buffer]);
    }

    finish() {
        const chunk = ensureArrayBufferBacked(this.writer!.finish());
        this.writer = undefined;
        return transfer(chunk, [chunk.buffer]);
    }
}

expose(PhotobookWorker);
