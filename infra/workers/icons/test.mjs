import assert from "node:assert/strict";
import test from "node:test";
import worker from "./src/index.ts";

const PNG = new Uint8Array([
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d,
]);
const WEBP = new Uint8Array([
    0x52, 0x49, 0x46, 0x46, 0x10, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50,
]);
const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10]);
const GIF = new Uint8Array([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x10, 0x00]);

function makeEnv(limitFn = async () => ({ success: true })) {
    return { MISSES: { limit: limitFn } };
}

function assertSecurityHeaders(res) {
    assert.equal(res.headers.get("Access-Control-Allow-Origin"), "*");
    assert.equal(
        res.headers.get("Cross-Origin-Resource-Policy"),
        "cross-origin",
    );
    assert.equal(res.headers.get("X-Content-Type-Options"), "nosniff");
    assert.equal(
        res.headers.get("Content-Security-Policy"),
        "default-src 'none'; sandbox",
    );
    assert.equal(res.headers.get("X-Frame-Options"), "DENY");
    assert.equal(res.headers.get("Referrer-Policy"), "no-referrer");
}

test("rejects unsupported HTTP methods before rate limiting or fetch", async (t) => {
    let limited = false;
    const env = makeEnv(async () => {
        limited = true;
        return { success: true };
    });
    const fetchMock = t.mock.method(globalThis, "fetch", async () =>
        assert.fail("Unexpected fetch"),
    );

    for (const method of ["HEAD", "POST", "PUT", "DELETE", "OPTIONS"]) {
        const res = await worker.fetch(
            new Request("https://icons.ente.com/v1/github.com", { method }),
            env,
        );
        assert.equal(res.status, 405);
        assert.equal(res.headers.get("Allow"), "GET");
        assert.equal(res.headers.get("Cache-Control"), "no-store");
        assertSecurityHeaders(res);
    }

    assert.equal(limited, false);
    assert.equal(fetchMock.mock.callCount(), 0);
});

test("rejects requests with auth headers before rate limiting or fetch", async (t) => {
    let limited = false;
    const env = makeEnv(async () => {
        limited = true;
        return { success: true };
    });
    const fetchMock = t.mock.method(globalThis, "fetch", async () =>
        assert.fail("Unexpected fetch"),
    );

    for (const headers of [
        { Authorization: "Bearer secret" },
        { "X-Auth-Token": "secret" },
    ]) {
        const res = await worker.fetch(
            new Request("https://icons.ente.com/v1/github.com", { headers }),
            env,
        );

        assert.equal(res.status, 400);
        assert.equal(res.headers.get("Cache-Control"), "no-store");
        assertSecurityHeaders(res);
    }

    assert.equal(limited, false);
    assert.equal(fetchMock.mock.callCount(), 0);
});

test("validates canonical path and public host before rate limiting", async (t) => {
    let limitCalls = 0;
    const env = makeEnv(async () => {
        limitCalls += 1;
        return { success: true };
    });
    const fetchMock = t.mock.method(globalThis, "fetch", async () =>
        assert.fail("Unexpected fetch"),
    );

    for (const url of [
        "https://icons.ente.com/",
        "https://icons.ente.com/v1/",
        "https://icons.ente.com/v1/github.com/",
        "https://icons.ente.com/v1/github.com/extra",
        "https://icons.ente.com/v1/github.com?size=128",
        "https://icons.ente.com/v1/GitHub.com",
        "https://icons.ente.com/v1/github.com.",
        "https://icons.ente.com/v1/github%2ecom",
        "https://icons.ente.com/v1/bücher.example",
        "https://icons.ente.com/v1/127.0.0.1",
        "https://icons.ente.com/v1/[::1]",
        "https://icons.ente.com/v1/localhost",
        "https://icons.ente.com/v1/service.local",
        "https://icons.ente.com/v1/db.internal",
        "https://icons.ente.com/v1/host.123",
        "https://icons.ente.com/v1/github.com:8443",
        "https://icons.ente.com/v1/user@github.com",
        "https://icons.ente.com/v1/icons.ente.com",
        "https://icons.ente.com/v1/icons.ente.io",
        "https://custom.test/v1/custom.test",
    ]) {
        const res = await worker.fetch(new Request(url), env);
        assert.equal(res.status, 400, `Expected 400 for ${url}`);
        assert.equal(res.headers.get("Cache-Control"), "no-store");
        assertSecurityHeaders(res);
    }

    assert.equal(limitCalls, 0);
    assert.equal(fetchMock.mock.callCount(), 0);
});

test("enforces MISSES rate limit and sets Retry-After", async (t) => {
    const seenKeys = [];
    const env = makeEnv(async ({ key }) => {
        seenKeys.push(key);
        return { success: false };
    });
    const fetchMock = t.mock.method(globalThis, "fetch", async () =>
        assert.fail("Unexpected fetch"),
    );

    const res = await worker.fetch(
        new Request("https://icons.ente.com/v1/github.com", {
            headers: { "CF-Connecting-IP": "203.0.113.5" },
        }),
        env,
    );

    assert.equal(res.status, 429);
    assert.equal(res.headers.get("Retry-After"), "60");
    assert.equal(res.headers.get("Cache-Control"), "no-store");
    assertSecurityHeaders(res);
    assert.deepEqual(seenKeys, ["203.0.113.5"]);
    assert.equal(fetchMock.mock.callCount(), 0);
});

test("fetches Google primary through gstatic redirect without forwarding client headers", async (t) => {
    t.mock.method(globalThis, "fetch", async (input, init) => {
        const url = typeof input === "string" ? input : input.url;
        const headers = new Headers(init?.headers);
        for (const h of [
            "CF-Connecting-IP",
            "X-Forwarded-For",
            "Cookie",
            "Authorization",
            "Referer",
            "User-Agent",
        ]) {
            assert.equal(headers.has(h), false);
        }
        assert.equal(init?.redirect, "manual");

        if (
            url ===
            "https://www.google.com/s2/favicons?domain=xn--bcher-kva.example&sz=128"
        ) {
            return new Response("redirecting", {
                status: 301,
                headers: {
                    Location:
                        "https://t2.gstatic.com/faviconV2?client=SOCIAL&url=http://xn--bcher-kva.example&size=128",
                },
            });
        }
        if (url.startsWith("https://t2.gstatic.com/faviconV2")) {
            return new Response(PNG, {
                status: 200,
                headers: {
                    "Content-Type": "application/octet-stream",
                    "Set-Cookie": "secret=1",
                },
            });
        }
        return assert.fail(`Unexpected URL: ${url}`);
    });

    const reqHeaders = {
        "CF-Connecting-IP": "198.51.100.1",
        "X-Forwarded-For": "198.51.100.1",
        Cookie: "session=abc",
        Referer: "https://auth.ente.io/",
        "User-Agent": "EnteAuth/1.0",
    };

    const getRes = await worker.fetch(
        new Request("https://icons.ente.com/v1/xn--bcher-kva.example", {
            headers: reqHeaders,
        }),
        makeEnv(),
    );
    assert.equal(getRes.status, 200);
    assert.equal(getRes.headers.get("Content-Type"), "image/png");
    assert.equal(getRes.headers.get("Content-Length"), String(PNG.byteLength));
    assert.equal(
        getRes.headers.get("Cache-Control"),
        "public, max-age=86400, s-maxage=604800",
    );
    assert.equal(getRes.headers.get("Set-Cookie"), null);
    assertSecurityHeaders(getRes);
    assert.deepEqual(new Uint8Array(await getRes.arrayBuffer()), PNG);
});

test("rejects Google redirect outside Google/gstatic and falls back to /apple-touch-icon.png", async (t) => {
    const seenUrls = [];

    t.mock.method(globalThis, "fetch", async (input) => {
        const url = typeof input === "string" ? input : input.url;
        seenUrls.push(url);
        if (url.startsWith("https://www.google.com/s2/favicons")) {
            return new Response(null, {
                status: 302,
                headers: { Location: "https://evil.example/payload.png" },
            });
        }
        if (url === "https://example.com/apple-touch-icon.png") {
            return new Response(PNG, { status: 200 });
        }
        return assert.fail(`Unexpected URL: ${url}`);
    });

    const res = await worker.fetch(
        new Request("https://icons.ente.com/v1/example.com"),
        makeEnv(),
    );
    assert.equal(res.status, 200);
    assert.equal(seenUrls.includes("https://evil.example/payload.png"), false);
});

test("ignores Google 404 globe PNG and restricts fallback redirects to same host or www", async (t) => {
    let googleBodyCancelled = false;

    t.mock.method(globalThis, "fetch", async (input) => {
        const url = typeof input === "string" ? input : input.url;
        if (url.startsWith("https://www.google.com/s2/favicons")) {
            const globeStream = new ReadableStream({
                start(controller) {
                    controller.enqueue(PNG);
                },
                cancel() {
                    googleBodyCancelled = true;
                },
            });
            return new Response(globeStream, {
                status: 404,
                headers: { "Content-Type": "image/png" },
            });
        }
        if (url === "https://example.com/apple-touch-icon.png") {
            return new Response(null, {
                status: 302,
                headers: {
                    Location: "https://www.example.com/apple-touch-icon.png",
                },
            });
        }
        if (url === "https://www.example.com/apple-touch-icon.png") {
            return new Response(PNG, { status: 200 });
        }
        return assert.fail(`Unexpected URL: ${url}`);
    });

    const allowedRes = await worker.fetch(
        new Request("https://icons.ente.com/v1/example.com"),
        makeEnv(),
    );
    assert.equal(googleBodyCancelled, true);
    assert.equal(allowedRes.status, 200);
    t.mock.restoreAll();

    for (const blockedTarget of [
        "http://127.0.0.1/secret.png",
        "https://other.example/icon.png",
    ]) {
        const seen = [];
        t.mock.method(globalThis, "fetch", async (input) => {
            const url = typeof input === "string" ? input : input.url;
            seen.push(url);
            if (url.startsWith("https://www.google.com/s2/favicons")) {
                return new Response(null, { status: 404 });
            }
            if (url === "https://example.com/apple-touch-icon.png") {
                return new Response(null, {
                    status: 302,
                    headers: { Location: blockedTarget },
                });
            }
            return assert.fail(`Unexpected URL: ${url}`);
        });

        const blockedRes = await worker.fetch(
            new Request("https://icons.ente.com/v1/example.com"),
            makeEnv(),
        );
        assert.equal(blockedRes.status, 404);
        assert.equal(
            blockedRes.headers.get("Cache-Control"),
            "public, max-age=3600, s-maxage=3600",
        );
        assert.equal(seen.includes(blockedTarget), false);
        t.mock.restoreAll();
    }
});

test("sniffs valid PNG, WebP, JPEG, GIF and rejects HTML, SVG, ICO, empty", async (t) => {
    for (const [bytes, mime] of [
        [PNG, "image/png"],
        [WEBP, "image/webp"],
        [JPEG, "image/jpeg"],
        [GIF, "image/gif"],
    ]) {
        t.mock.method(globalThis, "fetch", async () => new Response(bytes));
        const res = await worker.fetch(
            new Request("https://icons.ente.com/v1/example.com"),
            makeEnv(),
        );
        assert.equal(res.status, 200, `Expected 200 for ${mime}`);
        assert.equal(res.headers.get("Content-Type"), mime);
        t.mock.restoreAll();
    }

    const enc = new TextEncoder();
    const ico = new Uint8Array([
        0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x10, 0x10,
    ]);
    for (const bad of [
        new Uint8Array(0),
        enc.encode("<html>404</html>"),
        enc.encode("<svg></svg>"),
        ico,
    ]) {
        t.mock.method(globalThis, "fetch", async (input) => {
            const url = typeof input === "string" ? input : input.url;
            return url.startsWith("https://www.google.com/s2/favicons")
                ? new Response(bad, {
                      status: 200,
                      headers: { "Content-Type": "image/png" },
                  })
                : new Response(null, { status: 404 });
        });
        const res = await worker.fetch(
            new Request("https://icons.ente.com/v1/example.com"),
            makeEnv(),
        );
        assert.equal(res.status, 502);
        t.mock.restoreAll();
    }
});

test("cancels stream when body exceeds 256 KiB despite lied Content-Length", async (t) => {
    let cancelled = false;

    t.mock.method(globalThis, "fetch", async (input) => {
        const url = typeof input === "string" ? input : input.url;
        if (url.startsWith("https://www.google.com/s2/favicons")) {
            const stream = new ReadableStream({
                pull(controller) {
                    controller.enqueue(new Uint8Array(64 * 1024));
                },
                cancel() {
                    cancelled = true;
                },
            });
            return new Response(stream, {
                status: 200,
                headers: { "Content-Length": "1024" },
            });
        }
        return new Response(null, { status: 404 });
    });

    const res = await worker.fetch(
        new Request("https://icons.ente.com/v1/example.com"),
        makeEnv(),
    );
    assert.equal(res.status, 502);
    assert.equal(cancelled, true);
});

test("respects upstream Cache-Control private and no-store", async (t) => {
    for (const directive of ["private", "no-store", "private, max-age=60"]) {
        t.mock.method(
            globalThis,
            "fetch",
            async () =>
                new Response(PNG, { headers: { "Cache-Control": directive } }),
        );
        const res = await worker.fetch(
            new Request("https://icons.ente.com/v1/example.com"),
            makeEnv(),
        );
        assert.equal(res.status, 200);
        assert.equal(res.headers.get("Cache-Control"), "no-store");
        t.mock.restoreAll();
    }
});

test("applies failure status and cacheability matrix", async (t) => {
    for (const c of [
        {
            google: () => new Response(null, { status: 404 }),
            fallback: () => new Response(null, { status: 404 }),
            expectedStatus: 404,
            expectedCache: "public, max-age=3600, s-maxage=3600",
        },
        {
            google: () => new Response(null, { status: 404 }),
            fallback: () => new Response(null, { status: 403 }),
            expectedStatus: 404,
            expectedCache: "public, max-age=3600, s-maxage=3600",
        },
        {
            google: () => new Response(null, { status: 404 }),
            fallback: () =>
                new Response("<html>SPA</html>", {
                    status: 200,
                    headers: { "Content-Type": "text/html" },
                }),
            expectedStatus: 404,
            expectedCache: "public, max-age=3600, s-maxage=3600",
        },
        {
            google: () => new Response(null, { status: 404 }),
            fallback: () => new Response(null, { status: 503 }),
            expectedStatus: 502,
            expectedCache: "no-store",
        },
        {
            google: () => new Response(null, { status: 503 }),
            fallback: () => new Response(null, { status: 404 }),
            expectedStatus: 502,
            expectedCache: "no-store",
        },
        {
            google: () => new Response(null, { status: 403 }),
            fallback: () => new Response(null, { status: 404 }),
            expectedStatus: 502,
            expectedCache: "no-store",
        },
    ]) {
        t.mock.method(globalThis, "fetch", async (input) => {
            const url = typeof input === "string" ? input : input.url;
            return url.startsWith("https://www.google.com/s2/favicons")
                ? c.google()
                : c.fallback();
        });

        const res = await worker.fetch(
            new Request("https://icons.ente.com/v1/example.com"),
            makeEnv(),
        );
        assert.equal(res.status, c.expectedStatus);
        assert.equal(res.headers.get("Cache-Control"), c.expectedCache);
        t.mock.restoreAll();
    }
});

test("aborts stalled response body after headers on deadline -> 504 no-store", async (t) => {
    t.mock.timers.enable({ apis: ["setTimeout", "Date"] });
    let bodyCancelled = false;

    t.mock.method(globalThis, "fetch", async () => {
        const stalled = new ReadableStream({
            start() {},
            cancel() {
                bodyCancelled = true;
            },
        });
        return new Response(stalled, {
            status: 200,
            headers: { "Content-Type": "image/png" },
        });
    });

    const pending = worker.fetch(
        new Request("https://icons.ente.com/v1/example.com"),
        makeEnv(),
    );
    await new Promise((resolve) => setImmediate(resolve));
    t.mock.timers.tick(5000);

    const res = await pending;
    assert.equal(res.status, 504);
    assert.equal(res.headers.get("Cache-Control"), "no-store");
    assert.equal(bodyCancelled, true);
});

test("does not log requested domains to console", async (t) => {
    const logs = [];
    for (const level of ["log", "info", "warn", "error", "debug"]) {
        t.mock.method(console, level, (...args) => {
            logs.push(args.join(" "));
        });
    }

    t.mock.method(globalThis, "fetch", async () => {
        throw new Error("Network failure");
    });

    const res = await worker.fetch(
        new Request("https://icons.ente.com/v1/secret-tenant.example"),
        makeEnv(),
    );
    assert.equal(res.status, 502);
    assert.equal(logs.length, 0);
});
