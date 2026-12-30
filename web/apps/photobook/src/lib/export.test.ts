import JSZip from "jszip";
import assert from "node:assert/strict";
import { afterAll, beforeAll, test, vi } from "vitest";
import { makeBlankPage } from "./bookPages";
import * as db from "./db";
import {
    exportPdfX4Pages,
    exportPngPagesZip,
    renderPageToCanvas,
} from "./export";
import { applyVariant } from "./layouts";
import * as pdfx from "./pdfx";
import {
    DEFAULT_PRINT_SELECTION,
    getBindingPrintSelection,
    PrintExportValidationError,
    type PrintSelection,
} from "./printProducts";

const sizeMm = 210;

test("print rendering applies each photo rotation and restores the canvas transform", async () => {
    const page = {
        ...makeBlankPage(),
        slots: applyVariant("4-grid", ["a", "b", "c", "d"]).map(
            (slot, index) => ({
                ...slot,
                rotation: index * 90,
                cropZoom: 1.4,
                cropX: 0.2,
                cropY: 0.8,
            }),
        ),
    };
    const result = (await renderPageToCanvas(
        page,
        (id) => Promise.resolve(`test:${id}`),
        1000,
        1000,
    )) as unknown as CanvasRecord;
    assert.equal(result.imageDraws.length, 4);
    for (const [index, draw] of result.imageDraws.entries()) {
        const slot = page.slots[index]!;
        assert.ok(Math.abs(draw.rotation - (index * Math.PI) / 2) < 1e-8);
        assert.ok(draw.x <= slot.x * 10 + 1e-8);
        assert.ok(draw.y <= slot.y * 10 + 1e-8);
        assert.ok(draw.x + draw.width >= (slot.x + slot.width) * 10 - 1e-8);
        assert.ok(draw.y + draw.height >= (slot.y + slot.height) * 10 - 1e-8);
    }
});

interface TextDraw {
    text: string;
    x: number;
    y: number;
    fontSize: number;
    align: string;
}
interface CanvasRecord {
    width: number;
    height: number;
    marks: string[];
    textDraws: TextDraw[];
    imageDraws: {
        x: number;
        y: number;
        width: number;
        height: number;
        rotation: number;
    }[];
    blackInk?: {
        width: number;
        height: number;
        leftMm: number;
        topMm: number;
        pixelsPerMm: number;
        inkedPixels: number;
    }[];
}
const documentDescriptor = Object.getOwnPropertyDescriptor(
    globalThis,
    "document",
);
const imageDescriptor = Object.getOwnPropertyDescriptor(globalThis, "Image");
const fileReaderDescriptor = Object.getOwnPropertyDescriptor(
    globalThis,
    "FileReader",
);
let canvasCount = 0;

beforeAll(() => {
    vi.spyOn(db, "getPhotoBlob").mockResolvedValue(new Blob(["photo"]));
    Object.defineProperty(globalThis, "document", {
        configurable: true,
        value: {
            fonts: { ready: Promise.resolve() },
            createElement(tag: string) {
                assert.equal(tag, "canvas");
                canvasCount++;
                const canvas: CanvasRecord = {
                    width: 0,
                    height: 0,
                    marks: [],
                    textDraws: [],
                    imageDraws: [],
                };
                let transform = { x: 0, y: 0, rotation: 0 };
                const transforms: (typeof transform)[] = [];
                return Object.assign(canvas, {
                    getContext: () => ({
                        font: "10px sans-serif",
                        textAlign: "left",
                        save() {
                            transforms.push({ ...transform });
                        },
                        restore() {
                            transform = transforms.pop()!;
                        },
                        beginPath: vi.fn(),
                        rect: vi.fn(),
                        clip: vi.fn(),
                        translate(x: number, y: number) {
                            const cos = Math.cos(transform.rotation);
                            const sin = Math.sin(transform.rotation);
                            transform.x += x * cos - y * sin;
                            transform.y += x * sin + y * cos;
                        },
                        rotate(angle: number) {
                            transform.rotation += angle;
                        },
                        scale: vi.fn(),
                        fillRect: vi.fn(),
                        getImageData(
                            _x: number,
                            _y: number,
                            width: number,
                            height: number,
                        ) {
                            const data = new Uint8ClampedArray(
                                width * height * 4,
                            );
                            const red = canvas.marks.join().includes("🌊")
                                ? 200
                                : 0;
                            data.set([red, 0, 0, 255]);
                            return { data };
                        },
                        measureText(text: string) {
                            return {
                                width:
                                    text.length *
                                    Number(/([\d.]+)px/.exec(this.font)![1]!) *
                                    0.6,
                            };
                        },
                        fillText(text: string, x: number, y: number) {
                            canvas.marks.push(text);
                            canvas.textDraws.push({
                                text,
                                x,
                                y,
                                fontSize: Number(
                                    /([\d.]+)px/.exec(this.font)![1]!,
                                ),
                                align: this.textAlign,
                            });
                        },
                        drawImage(
                            image: HTMLImageElement,
                            x: number,
                            y: number,
                            width: number,
                            height: number,
                        ) {
                            canvas.marks.push(
                                image.src === "/ente-branding.svg"
                                    ? "ente-logo"
                                    : "photo",
                            );
                            const cos = Math.cos(transform.rotation);
                            const sin = Math.sin(transform.rotation);
                            const corners = [
                                [x, y],
                                [x + width, y],
                                [x, y + height],
                                [x + width, y + height],
                            ].map(([px, py]) => ({
                                x: transform.x + px! * cos - py! * sin,
                                y: transform.y + px! * sin + py! * cos,
                            }));
                            const left = Math.min(
                                ...corners.map((corner) => corner.x),
                            );
                            const top = Math.min(
                                ...corners.map((corner) => corner.y),
                            );
                            canvas.imageDraws.push({
                                x: left,
                                y: top,
                                width:
                                    Math.max(
                                        ...corners.map((corner) => corner.x),
                                    ) - left,
                                height:
                                    Math.max(
                                        ...corners.map((corner) => corner.y),
                                    ) - top,
                                rotation: transform.rotation,
                            });
                        },
                    }),
                    toBlob(callback: BlobCallback) {
                        callback(
                            new Blob([JSON.stringify(canvas)], {
                                type: "image/png",
                            }),
                        );
                    },
                });
            },
        },
    });
    Object.defineProperty(globalThis, "Image", {
        configurable: true,
        value: class {
            naturalWidth = 844;
            naturalHeight = 264;
            onload: (() => void) | null = null;
            private url = "";
            get src() {
                return this.url;
            }
            set src(value: string) {
                this.url = value;
                queueMicrotask(() => this.onload?.());
            }
        },
    });
    Object.defineProperty(globalThis, "FileReader", {
        configurable: true,
        value: class {
            onload:
                ((event: { target: { result: ArrayBuffer } }) => void) | null =
                null;
            onerror: ((event: { target: { error: unknown } }) => void) | null =
                null;
            readAsArrayBuffer(blob: Blob) {
                blob.arrayBuffer().then(
                    (result) => this.onload?.({ target: { result } }),
                    (error: unknown) => this.onerror?.({ target: { error } }),
                );
            }
        },
    });
    vi.spyOn(pdfx, "createPdfWriter").mockImplementation((size) => {
        const pages: CanvasRecord[] = [];
        return Promise.resolve({
            addPage: (canvas, blackInk) => {
                pages.push({
                    ...(canvas as unknown as CanvasRecord),
                    blackInk: blackInk.map(({ coverage, ...shape }) => ({
                        ...shape,
                        inkedPixels: coverage.filter(Boolean).length,
                    })),
                });
                return Promise.resolve();
            },
            finish: () =>
                Promise.resolve(
                    new Blob([JSON.stringify({ pages, size })], {
                        type: "application/pdf",
                    }),
                ),
            dispose: vi.fn(),
        });
    });
});

afterAll(() => {
    vi.restoreAllMocks();
    for (const [key, descriptor] of [
        ["document", documentDescriptor],
        ["Image", imageDescriptor],
        ["FileReader", fileReaderDescriptor],
    ] as const) {
        if (descriptor) Object.defineProperty(globalThis, key, descriptor);
        else Reflect.deleteProperty(globalThis, key);
    }
});

function bookWithBlankPage(count: number) {
    const pages = Array.from({ length: count }, (_, i) => ({
        ...makeBlankPage(),
        slots: i === 0 ? applyVariant("1-full", ["cover-photo"]) : [],
        centerText:
            i === 0 || i === 10 || i === count - 1 ? "" : `Page ${i + 1}`,
    }));
    return pages;
}

test("layflat and softcover export the same content without printer-added blanks", async () => {
    const pages = bookWithBlankPage(24);
    const original = structuredClone(pages);
    const layflat = await exportPdfX4Pages(
        pages,
        getBindingPrintSelection("Layflat"),
    );
    const softcover = await exportPdfX4Pages(
        pages,
        getBindingPrintSelection("Softcover"),
    );
    assert.deepEqual(
        JSON.parse(await layflat.text()),
        JSON.parse(await softcover.text()),
    );
    assert.equal(
        (JSON.parse(await layflat.text()) as { pages: CanvasRecord[] }).pages
            .length,
        24,
    );
    assert.deepEqual(pages, original);
});

test("a missing photo cannot silently produce an incomplete print page", async () => {
    const page = {
        ...makeBlankPage(),
        slots: applyVariant("1-full", ["missing-photo"]),
    };
    await assert.rejects(
        renderPageToCanvas(page, () => Promise.resolve(null), 2480, 2480),
        /photo is missing/,
    );
});

test(`${sizeMm} mm PDF export preserves all 24 pages including a blank interior page`, async () => {
    const pages = bookWithBlankPage(24);
    const original = structuredClone(pages);
    const blob = await exportPdfX4Pages(pages, DEFAULT_PRINT_SELECTION);
    const result = JSON.parse(await blob.text()) as {
        pages: CanvasRecord[];
        size: pdfx.PdfXPageSize;
    };

    assert.equal(result.pages.length, 24);
    assert.deepEqual(
        result.pages.map((page) => page.marks),
        pages.map((page, i) =>
            i === 0
                ? ["photo"]
                : i === 23
                  ? ["ente-logo"]
                  : page.centerText
                    ? [page.centerText]
                    : [],
        ),
    );
    assert.deepEqual(result.size, {
        widthMm: 210,
        heightMm: 210,
        widthPx: 2480,
        heightPx: 2480,
    });
    assert.deepEqual(pages, original);
});

test("PDF export prints captions in black ink instead of in the page image", async () => {
    const pages = bookWithBlankPage(24).map((page, i) => ({
        ...page,
        slots: i === 0 ? applyVariant("1-moderate", ["cover-photo"]) : [],
        centerText: "",
        topCaption: ["Title", "Went kayaking", "Waves 🌊"][i] ?? "",
        bottomCaption: i === 1 ? "in the seas" : "",
    }));
    const blob = await exportPdfX4Pages(pages, DEFAULT_PRINT_SELECTION);
    const [cover, captioned, emoji] = (
        JSON.parse(await blob.text()) as { pages: CanvasRecord[] }
    ).pages;

    assert.deepEqual(cover!.marks, ["photo", "Title"]);
    assert.deepEqual(cover!.blackInk, []);
    assert.deepEqual(captioned!.marks, []);
    assert.equal(captioned!.blackInk!.length, 2);
    for (const shape of captioned!.blackInk!) {
        assert.equal(shape.inkedPixels, 1);
        assert.ok(shape.leftMm >= 9.9);
        assert.ok(shape.topMm >= 9.9);
        assert.ok(shape.leftMm + shape.width / shape.pixelsPerMm <= 200.1);
        assert.ok(shape.topMm + shape.height / shape.pixelsPerMm <= 200.1);
    }
    assert.deepEqual(emoji!.marks, ["Waves 🌊"]);
    assert.deepEqual(emoji!.blackInk, []);
});

test("PDF export adds an even-count blank immediately before the back cover", async () => {
    const pages = bookWithBlankPage(23);
    const blob = await exportPdfX4Pages(pages, DEFAULT_PRINT_SELECTION);
    const result = JSON.parse(await blob.text()) as { pages: CanvasRecord[] };

    assert.equal(result.pages.length, 24);
    assert.deepEqual(result.pages[10]!.marks, [], "retains the existing blank");
    assert.deepEqual(result.pages[21]!.marks, ["Page 22"]);
    assert.deepEqual(
        result.pages[22]!.marks,
        [],
        "adds the extra blank before the back cover",
    );
    assert.deepEqual(result.pages[23]!.marks, ["ente-logo"]);
    assert.equal(pages.length, 23, "does not mutate the input book");
});

for (const count of [23, 24]) {
    test(`PNG export preserves blanks and cover order for a ${count}-page input`, async () => {
        const blob = await exportPngPagesZip(
            bookWithBlankPage(count),
            DEFAULT_PRINT_SELECTION,
        );
        const zip = await JSZip.loadAsync(await blob.arrayBuffer());
        const names = Object.keys(zip.files);

        assert.equal(names.length, 24);
        assert.deepEqual(
            names,
            Array.from(
                { length: 24 },
                (_, i) => `page_${String(i + 1).padStart(3, "0")}.png`,
            ),
        );
        const blank = JSON.parse(
            await zip.file("page_011.png")!.async("string"),
        ) as CanvasRecord;
        const back = JSON.parse(
            await zip.file("page_024.png")!.async("string"),
        ) as CanvasRecord;
        assert.deepEqual(blank.marks, []);
        assert.deepEqual(back.marks, ["ente-logo"]);
        assert.equal(back.width, 2480);
        assert.equal(back.height, 2480);
    });
}

for (const [format, runExport] of [
    ["PDF", exportPdfX4Pages],
    ["PNG", exportPngPagesZip],
] as const) {
    test(`${format} rejects invalid product counts before rendering or reporting progress`, async () => {
        for (const count of [0, 2, 16, 101]) {
            const before = canvasCount;
            let progressCalls = 0;
            await assert.rejects(
                runExport(
                    bookWithBlankPage(count),
                    DEFAULT_PRINT_SELECTION,
                    () => {
                        progressCalls++;
                    },
                ),
                PrintExportValidationError,
            );
            assert.equal(canvasCount, before);
            assert.equal(progressCalls, 0);
        }
    });

    test(`${format} cannot bypass validation with an unknown product or unsupported size`, async () => {
        for (const selection of [
            { productId: "unknown", sizeMm: 210 },
            { productId: "layflat-gloss-190", sizeMm: 211 },
            { productId: "softcover-gloss-150", sizeMm: 211 },
        ] as PrintSelection[]) {
            const before = canvasCount;
            await assert.rejects(
                runExport(bookWithBlankPage(24), selection),
                PrintExportValidationError,
            );
            assert.equal(canvasCount, before);
        }
    });
}

test("softcover requires 24 pages and rejects the former 20-page minimum", async () => {
    const selection: PrintSelection = {
        productId: "softcover-gloss-150",
        sizeMm: 210,
    };
    for (const runExport of [exportPdfX4Pages, exportPngPagesZip]) {
        await assert.rejects(
            runExport(bookWithBlankPage(20), selection),
            PrintExportValidationError,
        );
    }
    const pages = bookWithBlankPage(24);
    const pdf = JSON.parse(
        await (await exportPdfX4Pages(pages, selection)).text(),
    ) as { pages: CanvasRecord[] };
    const png = await exportPngPagesZip(pages, selection);
    const zip = await JSZip.loadAsync(await png.arrayBuffer());
    assert.equal(pdf.pages.length, 24);
    assert.equal(Object.keys(zip.files).length, 24);
});

test("PNG dimensions match 210 mm pages at 300 DPI", async () => {
    const blob = await exportPngPagesZip(
        bookWithBlankPage(24),
        DEFAULT_PRINT_SELECTION,
    );
    const zip = await JSZip.loadAsync(await blob.arrayBuffer());
    const page = JSON.parse(
        await zip.file("page_001.png")!.async("string"),
    ) as CanvasRecord;
    assert.equal(page.width, 2480);
    assert.equal(page.height, page.width);
});

test(`${sizeMm} mm rendering centres captions between the photo and paper edge`, async () => {
    for (const variant of ["2-side", "1-moderate", "1-padded"]) {
        const isFrontCover = variant.startsWith("1-");
        const page = {
            ...makeBlankPage(),
            slots: applyVariant(
                variant,
                isFrontCover ? ["photo"] : ["photo-1", "photo-2"],
            ),
            topCaption: "Summer",
            bottomCaption: "2026",
        };
        const sizePx = Math.round((sizeMm / 25.4) * 300);
        const result = (await renderPageToCanvas(
            page,
            (id) => Promise.resolve(`test:${id}`),
            sizePx,
            sizePx,
            false,
            isFrontCover,
        )) as unknown as CanvasRecord;
        assert.equal(result.imageDraws.length, page.slots.length);
        assert.equal(result.textDraws.length, 2);
        const photoTop = Math.min(...result.imageDraws.map((draw) => draw.y));
        const photoBottom = Math.max(
            ...result.imageDraws.map((draw) => draw.y + draw.height),
        );
        const [topCaption, bottomCaption] = result.textDraws;
        assert.ok(topCaption && bottomCaption);
        const topPhotoGap = photoTop - topCaption.y - topCaption.fontSize * 0.7;
        const topEdgeGap = topCaption.y - topCaption.fontSize * 0.7;
        const bottomPhotoGap =
            bottomCaption.y - bottomCaption.fontSize * 0.7 - photoBottom;
        const bottomEdgeGap =
            sizePx - bottomCaption.y - bottomCaption.fontSize * 0.7;
        assert.ok(
            Math.abs(topPhotoGap - topEdgeGap) < 1e-6,
            "top caption has equal whitespace above and below",
        );
        assert.ok(
            Math.abs(bottomPhotoGap - bottomEdgeGap) < 1e-6,
            "bottom caption has equal whitespace above and below",
        );
        assert.ok(
            ((topCaption.y - topCaption.fontSize * 0.7) / sizePx) * sizeMm >=
                10 - 1e-6,
        );
        assert.ok(
            ((sizePx - bottomCaption.y - bottomCaption.fontSize * 0.7) /
                sizePx) *
                sizeMm >=
                10 - 1e-6,
        );
        const empty = (await renderPageToCanvas(
            { ...page, topCaption: "", bottomCaption: "" },
            (id) => Promise.resolve(`test:${id}`),
            sizePx,
            sizePx,
            false,
            isFrontCover,
        )) as unknown as CanvasRecord;
        assert.deepEqual(
            empty.textDraws,
            [],
            "editor placeholders are never exported",
        );
        assert.deepEqual(
            empty.imageDraws,
            result.imageDraws,
            "adding a caption does not shift the photos",
        );
    }
});

test(`${sizeMm} mm rendering keeps caption and custom-text bounds at least 10 mm from the trim`, async () => {
    const text = "A long caption. ".repeat(30);
    const page = {
        ...makeBlankPage(),
        slots: applyVariant("1-moderate", ["photo"]),
        topCaption: "Ordinary caption",
        bottomCaption: text,
        textBlocks: [
            {
                id: "text",
                text: "Saved text outside the page",
                x: 110,
                y: 110,
                width: 45,
                height: 15,
                fontSize: 6,
                rotation: 0,
                color: "#555555",
                style: "body" as const,
                alignment: "left" as const,
            },
        ],
    };
    const original = structuredClone(page);
    const sizePx = Math.round((sizeMm / 25.4) * 300);
    const result = (await renderPageToCanvas(
        page,
        (id) => Promise.resolve(`test:${id}`),
        sizePx,
        sizePx,
    )) as unknown as CanvasRecord;
    const safe = (10 / sizeMm) * sizePx;
    assert.equal(result.textDraws.length, 3);
    for (const draw of result.textDraws) {
        const width = draw.text.length * draw.fontSize * 0.6;
        const left = draw.align === "center" ? draw.x - width / 2 : draw.x;
        assert.ok(left >= safe - 1e-6);
        assert.ok(left + width <= sizePx - safe + 1e-6);
        assert.ok(draw.y - draw.fontSize * 0.7 >= safe - 1e-6);
        assert.ok(draw.y + draw.fontSize * 0.7 <= sizePx - safe + 1e-6);
    }
    assert.deepEqual(
        page,
        original,
        "export corrects legacy positions without mutating the book",
    );
});

test(`${sizeMm} mm rendering keeps saved captions on photo-less pages`, async () => {
    const page = {
        ...makeBlankPage(),
        centerText: "Summer\n2026",
        topCaption: "Top",
        bottomCaption: "Bottom",
    };
    const original = structuredClone(page);
    const sizePx = Math.round((sizeMm / 25.4) * 300);
    const empty = (await renderPageToCanvas(
        makeBlankPage(),
        () => Promise.resolve(null),
        sizePx,
        sizePx,
    )) as unknown as CanvasRecord;
    assert.deepEqual(
        empty.textDraws,
        [],
        "never exports Add text... on an empty page",
    );
    const result = (await renderPageToCanvas(
        page,
        () => Promise.resolve(null),
        sizePx,
        sizePx,
    )) as unknown as CanvasRecord;
    assert.deepEqual(
        result.textDraws.map((draw) => draw.text),
        ["Summer", "2026", "Top", "Bottom"],
    );
    assert.ok(
        result.textDraws.every(
            (draw) => draw.align === "center" && draw.x === sizePx / 2,
        ),
    );
    assert.ok(
        Math.abs(
            (result.textDraws[0]!.y + result.textDraws[1]!.y) / 2 - sizePx / 2,
        ) < 1e-6,
    );
    const withPhoto = (await renderPageToCanvas(
        { ...page, slots: applyVariant("1-moderate", ["photo"]) },
        (id) => Promise.resolve(`test:${id}`),
        sizePx,
        sizePx,
    )) as unknown as CanvasRecord;
    assert.deepEqual(
        withPhoto.textDraws.map((draw) => draw.text),
        ["Top", "Bottom"],
    );
    assert.deepEqual(page, original, "hiding text retains the saved value");
});

test(`${sizeMm} mm rendering places the entire back logo inside the safe area`, async () => {
    const sizePx = Math.round((sizeMm / 25.4) * 300);
    const result = (await renderPageToCanvas(
        makeBlankPage(),
        () => Promise.resolve(null),
        sizePx,
        sizePx,
        true,
    )) as unknown as CanvasRecord;
    assert.equal(result.imageDraws.length, 1);
    const logo = result.imageDraws[0]!;
    const bottomGapMm = ((sizePx - logo.y - logo.height) / sizePx) * sizeMm;
    assert.ok(bottomGapMm >= 10 - 1e-6);
    assert.ok(Math.abs(bottomGapMm - 10) < 1e-6);
});

test(`${sizeMm} mm exports wrap page text at the same size as the cover title`, async () => {
    const centerText =
        "John didn't practise or sit around in his room thinking about drumming, he just did it and was magnificent.";
    const page = { ...makeBlankPage(), centerText };
    const sizePx = Math.round((sizeMm / 25.4) * 300);
    const result = (await renderPageToCanvas(
        page,
        () => Promise.resolve(null),
        sizePx,
        sizePx,
    )) as unknown as CanvasRecord;
    const cover = (await renderPageToCanvas(
        {
            ...makeBlankPage(),
            slots: applyVariant("1-padded", ["photo"]),
            topCaption: "Summer",
        },
        (id) => Promise.resolve(`test:${id}`),
        sizePx,
        sizePx,
        false,
        true,
    )) as unknown as CanvasRecord;
    assert.ok(
        result.textDraws.length > 1,
        "a paragraph wraps without manual line breaks",
    );
    assert.equal(
        result.textDraws.map((draw) => draw.text).join(" "),
        centerText,
    );
    for (const draw of result.textDraws) {
        assert.equal(draw.align, "center");
        assert.equal(draw.x, sizePx / 2);
        assert.equal(
            draw.fontSize,
            cover.textDraws[0]!.fontSize,
            "page text matches the rendered cover title size",
        );
        assert.ok(draw.text.length * draw.fontSize * 0.6 <= sizePx * 0.64);
    }
    const first = result.textDraws[0]!;
    const last = result.textDraws.at(-1)!;
    assert.ok(Math.abs((first.y + last.y) / 2 - sizePx / 2) < 1e-6);
    assert.equal(page.centerText, centerText);
});
