import { afterEach, expect, test, vi } from "vitest";
import { fetchCurrency } from "./pricing";

afterEach(() => vi.unstubAllGlobals());

test.each(["DE", "FR", "CY", "GB", "CH", "NO", "IS", "UA"])(
    "uses EUR for an IP located in %s",
    async (country) => {
        const fetch = vi
            .fn<typeof globalThis.fetch>()
            .mockResolvedValue(
                new Response(
                    `h=photobooks.ente.com\ncolo=BOM\nloc=${country}\ntls=TLSv1.3\n`,
                ),
            );
        vi.stubGlobal("fetch", fetch);

        expect(await fetchCurrency()).toBe("EUR");
        expect(fetch).toHaveBeenCalledWith("/cdn-cgi/trace", {
            cache: "no-store",
        });
    },
);

test.each(["US", "IN", "AU", "CA", "JP", "XX"])(
    "uses USD for an IP located in %s",
    async (country) => {
        vi.stubGlobal(
            "fetch",
            vi
                .fn()
                .mockResolvedValue(new Response(`colo=FRA\nloc=${country}\n`)),
        );
        expect(await fetchCurrency()).toBe("USD");
    },
);

test("uses USD when Cloudflare does not return a country", async () => {
    vi.stubGlobal(
        "fetch",
        vi.fn().mockResolvedValue(new Response("colo=FRA\n")),
    );
    expect(await fetchCurrency()).toBe("USD");
});

test("reports an unavailable trace endpoint", async () => {
    vi.stubGlobal(
        "fetch",
        vi.fn().mockResolvedValue(new Response("", { status: 404 })),
    );
    await expect(fetchCurrency()).rejects.toThrow(
        "Could not detect pricing currency.",
    );
});
