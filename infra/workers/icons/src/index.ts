export interface Env {
    MISSES: RateLimit;
}

const TOTAL_DEADLINE_MS = 5_000;
const MAX_ICON_BYTES = 256 * 1024;
const IMAGE_ACCEPT =
    "image/png,image/webp,image/jpeg,image/gif;q=0.9,*/*;q=0.1";
const REDIRECT_STATUSES = new Set([301, 302, 303, 307, 308]);
const SELF_LOOP_HOSTS = new Set(["icons.ente.com", "icons.ente.io"]);
const RESERVED_TLDS = new Set([
    "local",
    "localhost",
    "internal",
    "arpa",
    "lan",
    "home",
    "corp",
    "intranet",
    "invalid",
    "test",
    "localdomain",
    "onion",
]);

const BASE_SECURITY_HEADERS: Record<string, string> = {
    "Access-Control-Allow-Origin": "*",
    "Cross-Origin-Resource-Policy": "cross-origin",
    "X-Content-Type-Options": "nosniff",
    "Content-Security-Policy": "default-src 'none'; sandbox",
    "X-Frame-Options": "DENY",
    "Referrer-Policy": "no-referrer",
};

type ImageMimeType = "image/png" | "image/webp" | "image/jpeg" | "image/gif";

type FetchOutcome =
    | {
          kind: "found";
          bytes: Uint8Array;
          contentType: ImageMimeType;
          cachePrivate: boolean;
      }
    | { kind: "not_found" }
    | { kind: "unusable" }
    | { kind: "transient_error" }
    | { kind: "timeout" };

export default {
    async fetch(request: Request, env: Env) {
        return handleRequest(request, env);
    },
} satisfies ExportedHandler<Env>;

export async function handleRequest(
    request: Request,
    env: Env,
    deadlineMs = TOTAL_DEADLINE_MS,
): Promise<Response> {
    if (request.method !== "GET") {
        return emptyResponse(405, {
            Allow: "GET",
            "Cache-Control": "no-store",
        });
    }

    if (
        request.headers.has("Authorization") ||
        request.headers.has("X-Auth-Token")
    ) {
        return emptyResponse(400, { "Cache-Control": "no-store" });
    }

    const requestUrl = safeParseUrl(request.url);
    const targetHost = requestUrl ? extractCanonicalHost(requestUrl) : null;
    if (!requestUrl || !targetHost) {
        return emptyResponse(400, { "Cache-Control": "no-store" });
    }

    const { success } = await env.MISSES.limit({
        key: request.headers.get("CF-Connecting-IP") ?? "local",
    });
    if (!success) {
        return emptyResponse(429, {
            "Retry-After": "60",
            "Cache-Control": "no-store",
        });
    }

    const requestHost = requestUrl.hostname.toLowerCase();
    const totalDeadlineAt = Date.now() + deadlineMs;
    const googleDeadlineAt = Math.min(
        totalDeadlineAt,
        Date.now() + Math.ceil(deadlineMs / 2),
    );

    const googleOutcome = await fetchIcon(
        `https://www.google.com/s2/favicons?domain=${targetHost}&sz=128`,
        2,
        googleDeadlineAt,
        isAllowedGoogleUrl,
    );
    if (googleOutcome.kind === "found") {
        return iconResponse(googleOutcome);
    }

    const fallbackOutcome = await fetchIcon(
        `https://${targetHost}/apple-touch-icon.png`,
        1,
        totalDeadlineAt,
        (candidate) => isAllowedFallbackUrl(candidate, targetHost, requestHost),
    );
    if (fallbackOutcome.kind === "found") {
        return iconResponse(fallbackOutcome);
    }

    if (googleOutcome.kind === "not_found") {
        const cacheControl =
            fallbackOutcome.kind === "not_found" ||
            fallbackOutcome.kind === "unusable"
                ? "public, max-age=3600, s-maxage=3600"
                : "no-store";
        return emptyResponse(404, { "Cache-Control": cacheControl });
    }

    const status =
        googleOutcome.kind === "timeout" || fallbackOutcome.kind === "timeout"
            ? 504
            : 502;
    return emptyResponse(status, { "Cache-Control": "no-store" });
}

function emptyResponse(
    status: number,
    extraHeaders: Record<string, string>,
): Response {
    return new Response(null, {
        status,
        headers: { ...BASE_SECURITY_HEADERS, ...extraHeaders },
    });
}

function iconResponse(
    icon: Extract<FetchOutcome, { kind: "found" }>,
): Response {
    const cacheControl = icon.cachePrivate
        ? "no-store"
        : "public, max-age=86400, s-maxage=604800";
    return new Response(icon.bytes as Uint8Array<ArrayBuffer>, {
        status: 200,
        headers: {
            ...BASE_SECURITY_HEADERS,
            "Content-Type": icon.contentType,
            "Content-Length": String(icon.bytes.byteLength),
            "Cache-Control": cacheControl,
        },
    });
}

function safeParseUrl(raw: string, base?: string): URL | null {
    try {
        return base !== undefined ? new URL(raw, base) : new URL(raw);
    } catch {
        return null;
    }
}

function extractCanonicalHost(requestUrl: URL): string | null {
    if (requestUrl.search !== "" || !requestUrl.pathname.startsWith("/v1/")) {
        return null;
    }
    const rawHost = requestUrl.pathname.slice(4);
    if (!rawHost || rawHost.includes("/") || rawHost.includes("%")) {
        return null;
    }
    return isValidPublicHost(rawHost, requestUrl.hostname) ? rawHost : null;
}

function isValidPublicHost(host: string, requestHost: string): boolean {
    if (host.length === 0 || host.length > 253) return false;
    if (/[:[\]@]/.test(host) || /^\d+\.\d+\.\d+\.\d+$/.test(host)) {
        return false;
    }

    const parsed = safeParseUrl(`https://${host}/`);
    if (
        !parsed ||
        parsed.port !== "" ||
        parsed.username !== "" ||
        parsed.password !== "" ||
        parsed.pathname !== "/" ||
        parsed.hostname !== host
    ) {
        return false;
    }

    const labels = host.split(".");
    if (labels.length < 2) return false;
    for (const label of labels) {
        if (!/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label)) {
            return false;
        }
    }

    const tld = labels[labels.length - 1];
    if (!tld || /^\d+$/.test(tld) || RESERVED_TLDS.has(tld)) return false;

    return host !== requestHost.toLowerCase() && !SELF_LOOP_HOSTS.has(host);
}

function hasBasicHttpsOrigin(url: URL | null): url is URL {
    return (
        url !== null &&
        url.protocol === "https:" &&
        url.port === "" &&
        url.username === "" &&
        url.password === ""
    );
}

function isAllowedGoogleUrl(rawUrl: string): URL | null {
    const parsed = safeParseUrl(rawUrl);
    if (!hasBasicHttpsOrigin(parsed)) return null;
    return parsed.hostname === "www.google.com" ||
        /^t[0-3]\.gstatic\.com$/.test(parsed.hostname)
        ? parsed
        : null;
}

function isAllowedFallbackUrl(
    rawUrl: string,
    targetHost: string,
    requestHost: string,
): URL | null {
    const parsed = safeParseUrl(rawUrl);
    if (!hasBasicHttpsOrigin(parsed)) return null;
    if (
        parsed.hostname !== targetHost &&
        parsed.hostname !== `www.${targetHost}`
    ) {
        return null;
    }
    return isValidPublicHost(parsed.hostname, requestHost) ? parsed : null;
}

function hasPrivateOrNoStore(headers: Headers): boolean {
    const cacheControl = headers.get("Cache-Control");
    return (
        cacheControl !== null &&
        /(?:^|,)\s*(?:private|no-store)(?:\s*(?:=|,|$))/i.test(cacheControl)
    );
}

async function cancelBody(response: Response): Promise<void> {
    await response.body?.cancel().catch(() => {});
}

async function fetchIcon(
    startUrl: string,
    maxRedirects: number,
    deadlineAt: number,
    isAllowedRedirect: (rawUrl: string) => URL | null,
): Promise<FetchOutcome> {
    let currentUrl = startUrl;

    for (let hop = 0; hop <= maxRedirects; hop += 1) {
        const remainingMs = deadlineAt - Date.now();
        if (remainingMs <= 0) return { kind: "timeout" };

        const controller = new AbortController();
        const timer = setTimeout(() => {
            controller.abort(
                new DOMException("Upstream timeout", "TimeoutError"),
            );
        }, remainingMs);

        let response: Response;
        try {
            response = await fetch(currentUrl, {
                method: "GET",
                redirect: "manual",
                headers: { Accept: IMAGE_ACCEPT },
                signal: controller.signal,
            });
        } catch {
            clearTimeout(timer);
            return controller.signal.aborted
                ? { kind: "timeout" }
                : { kind: "transient_error" };
        }

        if (REDIRECT_STATUSES.has(response.status)) {
            await cancelBody(response);
            clearTimeout(timer);
            if (hop === maxRedirects) return { kind: "transient_error" };

            const location = response.headers.get("Location");
            const nextUrl = location
                ? safeParseUrl(location, currentUrl)
                : null;
            const validated = nextUrl ? isAllowedRedirect(nextUrl.href) : null;
            if (!validated) return { kind: "unusable" };

            currentUrl = validated.href;
            continue;
        }

        try {
            if (response.status === 404 || response.status === 410) {
                await cancelBody(response);
                return { kind: "not_found" };
            }
            if (response.status === 403) {
                await cancelBody(response);
                return { kind: "unusable" };
            }
            if (response.status !== 200) {
                await cancelBody(response);
                return { kind: "transient_error" };
            }

            const body = await readBoundedBytes(
                response,
                MAX_ICON_BYTES,
                controller.signal,
            );
            if (body.kind === "timeout") return { kind: "timeout" };
            if (body.kind !== "ok") return { kind: "transient_error" };

            const contentType = sniffImageMime(body.bytes);
            if (!contentType) return { kind: "unusable" };

            return {
                kind: "found",
                bytes: body.bytes,
                contentType,
                cachePrivate: hasPrivateOrNoStore(response.headers),
            };
        } finally {
            clearTimeout(timer);
        }
    }

    return { kind: "transient_error" };
}

function readWithAbort(
    reader: ReadableStreamDefaultReader<Uint8Array>,
    signal: AbortSignal,
): Promise<ReadableStreamReadResult<Uint8Array>> {
    if (signal.aborted) return Promise.reject(signal.reason);
    return new Promise((resolve, reject) => {
        const onAbort = () => reject(signal.reason);
        signal.addEventListener("abort", onAbort, { once: true });
        reader.read().then(
            (result) => {
                signal.removeEventListener("abort", onAbort);
                resolve(result);
            },
            (err) => {
                signal.removeEventListener("abort", onAbort);
                reject(err);
            },
        );
    });
}

async function readBoundedBytes(
    response: Response,
    maxBytes: number,
    signal: AbortSignal,
): Promise<
    { kind: "ok"; bytes: Uint8Array } | { kind: "timeout" } | { kind: "error" }
> {
    const contentLengthHeader = response.headers.get("Content-Length");
    if (contentLengthHeader !== null && contentLengthHeader.trim() !== "") {
        const contentLength = Number(contentLengthHeader);
        if (Number.isFinite(contentLength) && contentLength > maxBytes) {
            await cancelBody(response);
            return { kind: "error" };
        }
    }

    if (!response.body) {
        return signal.aborted
            ? { kind: "timeout" }
            : { kind: "ok", bytes: new Uint8Array(0) };
    }

    const reader = response.body.getReader();
    const chunks: Uint8Array[] = [];
    let total = 0;

    try {
        while (true) {
            const { done, value } = await readWithAbort(reader, signal);
            if (done) break;
            total += value.byteLength;
            if (total > maxBytes) {
                await reader.cancel().catch(() => {});
                return { kind: "error" };
            }
            chunks.push(value);
        }

        const bytes = new Uint8Array(total);
        let offset = 0;
        for (const chunk of chunks) {
            bytes.set(chunk, offset);
            offset += chunk.byteLength;
        }
        return { kind: "ok", bytes };
    } catch {
        await reader.cancel().catch(() => {});
        return signal.aborted ? { kind: "timeout" } : { kind: "error" };
    } finally {
        reader.releaseLock();
    }
}

const IMAGE_SIGNATURES: ReadonlyArray<{
    mime: ImageMimeType;
    prefix: readonly number[];
    suffix?: { offset: number; bytes: readonly number[] };
}> = [
    {
        mime: "image/png",
        prefix: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
    },
    {
        mime: "image/webp",
        prefix: [0x52, 0x49, 0x46, 0x46],
        suffix: { offset: 8, bytes: [0x57, 0x45, 0x42, 0x50] },
    },
    { mime: "image/jpeg", prefix: [0xff, 0xd8, 0xff] },
    { mime: "image/gif", prefix: [0x47, 0x49, 0x46, 0x38, 0x37, 0x61] },
    { mime: "image/gif", prefix: [0x47, 0x49, 0x46, 0x38, 0x39, 0x61] },
];

function matchesBytes(
    bytes: Uint8Array,
    offset: number,
    expected: readonly number[],
): boolean {
    return (
        bytes.byteLength >= offset + expected.length &&
        expected.every((value, i) => bytes[offset + i] === value)
    );
}

function sniffImageMime(bytes: Uint8Array): ImageMimeType | null {
    if (bytes.byteLength < 6 || bytes.byteLength > MAX_ICON_BYTES) return null;
    for (const sig of IMAGE_SIGNATURES) {
        if (
            matchesBytes(bytes, 0, sig.prefix) &&
            (!sig.suffix ||
                matchesBytes(bytes, sig.suffix.offset, sig.suffix.bytes))
        ) {
            return sig.mime;
        }
    }
    return null;
}
