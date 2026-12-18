import assert from "node:assert/strict";
import { afterEach, expect, test, vi } from "vitest";
import { checkDelivery, createCheckout, uploadBook } from "./checkout";
import { DEFAULT_PRINT_SELECTION, getPrintBinding } from "./printProducts";

const book = { binding: "Layflat", pages: 24, title: "A weekend" } as const;
const upload = { id: "book-1", uploadId: "upload-1", token: "book-token" };

afterEach(() => vi.unstubAllGlobals());

test.each(["A weekend", ""])(
    "the default print selection uses Layflat for delivery and checkout with spine title %j",
    async (title) => {
        const binding = getPrintBinding(DEFAULT_PRINT_SELECTION);
        assert.ok(binding);
        const destination = { countryCode: "US" };
        const pdf = new Blob(["%PDF-book"]);
        const checkout = "https://shop.example/checkout";
        const fetch = vi
            .fn<typeof globalThis.fetch>()
            .mockResolvedValueOnce(new Response(null, { status: 204 }))
            .mockResolvedValueOnce(Response.json(upload))
            .mockResolvedValueOnce(Response.json({ partNumber: 1, etag: "a" }))
            .mockResolvedValueOnce(Response.json({ bytes: pdf.size }))
            .mockResolvedValueOnce(Response.json({ checkout }));
        vi.stubGlobal("fetch", fetch);

        expect(await checkDelivery(binding, book.pages, destination)).toBe(
            true,
        );
        const uploaded = await uploadBook(
            pdf,
            { ...book, binding, title },
            vi.fn(),
        );
        const checkedDestination = {
            ...destination,
            cover: binding,
            pages: book.pages,
        };
        expect(await createCheckout(uploaded, checkedDestination)).toBe(
            checkout,
        );
        expect(JSON.parse(fetch.mock.calls[0]![1]!.body as string)).toEqual({
            cover: "layflat",
            pages: book.pages,
            destination,
        });
        expect(JSON.parse(fetch.mock.calls[1]![1]!.body as string)).toEqual({
            cover: "layflat",
            pages: book.pages,
            title,
            bytes: pdf.size,
        });
        const [url, init] = fetch.mock.calls[4]!;
        expect(new URL(url as string).pathname).toBe(
            "/uploads/book-1/checkout",
        );
        expect(new Headers(init!.headers).get("X-Upload-Token")).toBe(
            upload.token,
        );
        expect(JSON.parse(init!.body as string)).toEqual(destination);
    },
);

test("checks delivery for the selected destination and book", async () => {
    const destination = { countryCode: "US" };
    const fetch = vi
        .fn<typeof globalThis.fetch>()
        .mockResolvedValueOnce(new Response(null, { status: 204 }))
        .mockResolvedValueOnce(new Response(null, { status: 422 }))
        .mockResolvedValueOnce(new Response(null, { status: 503 }));
    vi.stubGlobal("fetch", fetch);

    expect(await checkDelivery("Layflat", 24, destination)).toBe(true);
    expect(JSON.parse(fetch.mock.calls[0]![1]!.body as string)).toEqual({
        cover: "layflat",
        pages: 24,
        destination,
    });
    expect(await checkDelivery("Layflat", 24, destination)).toBe(false);
    await expect(checkDelivery("Layflat", 24, destination)).rejects.toThrow();
});

test("allows a dismissed delivery check to cancel its request", async () => {
    const controller = new AbortController();
    const fetch = vi.fn<typeof globalThis.fetch>(
        (_, init) =>
            new Promise((_, reject) => {
                init?.signal?.addEventListener("abort", () =>
                    reject(new DOMException("Aborted", "AbortError")),
                );
            }),
    );
    vi.stubGlobal("fetch", fetch);

    const check = checkDelivery(
        "Layflat",
        24,
        { countryCode: "US" },
        controller.signal,
    );
    const rejected = expect(check).rejects.toThrow();
    controller.abort();
    await rejected;
    expect(fetch).toHaveBeenCalledTimes(1);
});

test("uploads the exported bytes in order and retries only the failed part", async () => {
    const first = new Uint8Array(16 * 1024 * 1024).fill(42);
    const pdf = new Blob([first, "last page"]);
    const partNumbers: number[] = [];
    const uploaded: Blob[] = [];
    const progress: number[] = [];
    const fetch = vi.fn(async (input: string, init: RequestInit) => {
        const url = new URL(input);
        expect(new Headers(init.headers).get("X-Upload-Token")).toBe(
            url.pathname === "/uploads" ? null : upload.token,
        );
        if (url.pathname === "/uploads") {
            expect(await new Response(init.body).json()).toEqual({
                cover: "layflat",
                pages: book.pages,
                title: book.title,
                bytes: pdf.size,
            });
            return Response.json(upload);
        }
        expect(url.pathname).toBe("/uploads/book-1");
        expect(url.searchParams.get("uploadId")).toBe(upload.uploadId);
        if (init.method === "PUT") {
            const number = Number(url.searchParams.get("part"));
            partNumbers.push(number);
            if (partNumbers.length === 2)
                return new Response(null, { status: 503 });
            uploaded.push(init.body as Blob);
            return Response.json({ partNumber: number, etag: String(number) });
        }
        expect(init.method).toBe("POST");
        expect(await new Response(init.body).json()).toEqual([
            { partNumber: 1, etag: "1" },
            { partNumber: 2, etag: "2" },
        ]);
        return Response.json({ bytes: pdf.size });
    });
    vi.stubGlobal("fetch", fetch);
    expect(await uploadBook(pdf, book, (p) => progress.push(p))).toEqual({
        id: upload.id,
        token: upload.token,
    });
    expect(partNumbers).toEqual([1, 2, 2]);
    expect(
        Buffer.from(await new Blob(uploaded).arrayBuffer()).equals(
            Buffer.from(await pdf.arrayBuffer()),
        ),
    ).toBe(true);
    expect(progress.at(-1)).toBe(100);
});

test("checkout offers a retry without showing session details", async () => {
    vi.stubGlobal(
        "fetch",
        vi
            .fn()
            .mockResolvedValue(
                new Response("Upload session expired.", { status: 403 }),
            ),
    );
    await expect(createCheckout(upload, { countryCode: "US" })).rejects.toThrow(
        "Couldn't upload your photobook. Click Checkout to try again.",
    );
});

test("rejects a completed upload with the wrong byte count", async () => {
    const fetch = vi
        .fn<typeof globalThis.fetch>()
        .mockResolvedValueOnce(Response.json(upload))
        .mockResolvedValueOnce(Response.json({ partNumber: 1, etag: "a" }))
        .mockResolvedValueOnce(Response.json({ bytes: 0 }))
        .mockResolvedValueOnce(new Response(null, { status: 204 }));
    vi.stubGlobal("fetch", fetch);
    await expect(
        uploadBook(new Blob(["%PDF-book"]), book, vi.fn()),
    ).rejects.toThrow("incomplete");
    expect(fetch.mock.calls[3]?.[1]?.method).toBe("DELETE");
});
