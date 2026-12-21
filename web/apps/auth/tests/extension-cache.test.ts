import { logoutClearStateAgain } from "ente-accounts/services/logout";
import { clearSessionStorage } from "ente-base/session-storage";
import { afterEach, beforeEach, expect, test, vi } from "vitest";
import {
    finishExtensionSignIn,
    type PopupSession,
} from "../src/services/extension";
import {
    expireExtensionSession,
    popupCodes,
} from "../src/services/extension-cache";
import { getAuthCodesAndTimeOffset } from "../src/services/remote";

vi.mock("ente-base/app", () => ({
    isExtension: true,
    isDesktop: false,
    clientPackageName: "auth",
}));
vi.mock("ente-base/log", () => ({
    default: { error: vi.fn(), warn: vi.fn() },
}));
vi.mock("ente-base/session-storage", () => ({ clearSessionStorage: vi.fn() }));
vi.mock("ente-base/token", () => ({
    savedAuthToken: () => "token",
    ensureAuthToken: () => "token",
}));
vi.mock("ente-accounts/services/logout", () => ({
    logoutClearStateAgain: vi.fn(),
}));
vi.mock("ente-accounts/services/accounts-db", () => ({
    savedLocalUser: () => ({ id: 1, token: "token" }),
    savedKeyAttributes: () => ({}),
}));
vi.mock("ente-base/origins", () => ({
    apiOrigin: () => "https://example.org",
    apiURL: (path: string, query?: Record<string, string>) =>
        `${path}?${new URLSearchParams(query)}`,
}));
vi.mock("ente-auth-wasm", () => ({
    decryptMetadataJSON: ({ encryptedData }: { encryptedData: string }) =>
        encryptedData,
}));
vi.mock("@/services/code", () => ({
    codeFromURIString: (id: string, issuer: string) => ({ id, issuer }),
}));

const owner = JSON.stringify(["https://example.org", 1]);
const wrappedKey = { encryptedKey: "wrapped", header: "nonce" };
const entry = { id: "a", encryptedData: "saved", header: "h" };
const now = 1_800_000_000_000;
const request = vi.fn<typeof fetch>();

const storage = (values: Record<string, unknown>) => ({
    get: () => structuredClone(values),
    set: vi.fn((items: Record<string, unknown>) => {
        Object.assign(values, structuredClone(items));
        return Promise.resolve();
    }),
    remove: (keys: string | string[]) => {
        for (const key of [keys].flat()) Reflect.deleteProperty(values, key);
        return Promise.resolve();
    },
});

let session: PopupSession;
let cache: {
    owner: string;
    wrappedKey: typeof wrappedKey | null;
    entities: (typeof entry)[];
    sinceTime: number;
};
let local: ReturnType<typeof storage>;
let memory: ReturnType<typeof storage>;

beforeEach(() => {
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(now);
    session = {
        id: "session",
        owner,
        authenticatorKey: { key: "key", wrappedKey },
    };
    cache = { owner, wrappedKey, entities: [entry], sinceTime: 7 };
    local = storage({ authCache: cache });
    memory = storage({ authSession: session });
    vi.stubGlobal("chrome", {
        storage: { local, session: memory },
        extension: { getViews: () => [] },
        tabs: { getCurrent: () => ({ id: 3 }) },
    });
    vi.stubGlobal("window", { location: { search: "?popup=1" } });
    vi.stubGlobal("fetch", request.mockReset());
});

afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllGlobals();
});

test("Web skips the diff without an Auth key", async () => {
    expect(await getAuthCodesAndTimeOffset(null)).toEqual({ codes: [] });
    expect(request).not.toHaveBeenCalled();
});

test("Web loads all pages from zero without using the popup cache", async () => {
    const first = { ...entry, id: "b", updatedAt: 2, isDeleted: false };
    const deleted = Array.from({ length: 2499 }, (_, i) => ({
        id: String(i),
        updatedAt: 1,
        isDeleted: true,
        encryptedData: null,
        header: null,
    }));
    request.mockResolvedValueOnce(Response.json({ diff: [...deleted, first] }));
    request.mockResolvedValueOnce(
        Response.json({
            diff: [{ ...first, id: "c", updatedAt: 3 }],
            timestamp: (now + 500) * 1000,
        }),
    );

    expect(await getAuthCodesAndTimeOffset("key")).toMatchObject({
        codes: [{ id: "b" }, { id: "c" }],
        timeOffset: 500,
    });
    expect(request.mock.calls[0]?.[0]).toContain("sinceTime=0");
    expect(local.set).not.toHaveBeenCalled();
});

test("shows saved codes before the diff resolves, then coalesces opens and honors the cooldown", async () => {
    const pending = Promise.withResolvers<Response>();
    const rendered = Promise.withResolvers<unknown>();
    request.mockReturnValueOnce(pending.promise);
    const first = popupCodes(rendered.resolve);
    expect(await rendered.promise).toMatchObject({
        codes: [{ issuer: "saved" }],
    });
    const second = popupCodes(vi.fn());
    pending.resolve(
        Response.json({
            diff: [
                {
                    ...entry,
                    updatedAt: 8,
                    encryptedData: "updated",
                    isDeleted: false,
                },
            ],
        }),
    );
    for (const result of await Promise.all([first, second])) {
        expect(result).toMatchObject({ codes: [{ issuer: "updated" }] });
    }
    expect(request.mock.calls[0]?.[0]).toContain("sinceTime=7");
    vi.setSystemTime(now + 179_999);
    await popupCodes(vi.fn());
    expect(request).toHaveBeenCalledTimes(1);
    vi.setSystemTime(now + 180_000);
    request.mockResolvedValueOnce(
        Response.json({ diff: [], timestamp: (Date.now() + 1500) * 1000 }),
    );
    expect(await popupCodes(vi.fn())).toMatchObject({ timeOffset: 1500 });
    expect(request.mock.calls[1]?.[0]).toContain("sinceTime=8");
    expect(local.get().authCache).toMatchObject({
        timeOffset: 1500,
        sinceTime: 8,
    });
});

test("offline refresh preserves the snapshot and retries on the next open", async () => {
    request.mockRejectedValueOnce(new TypeError("Failed to fetch"));
    const offline = await popupCodes(vi.fn());
    expect(offline).toMatchObject({ codes: [{ issuer: "saved" }] });
    expect(offline).not.toHaveProperty("warning");
    expect(memory.set).not.toHaveBeenCalled();

    request.mockResolvedValueOnce(
        Response.json({ diff: [], timestamp: (Date.now() + 50) * 1000 }),
    );
    await popupCodes(vi.fn());
    expect(memory.get().authSession).toMatchObject({ syncedAt: now });
    expect(local.set).not.toHaveBeenCalled();
});

test.each(["owner", "key"])(
    "a mismatched %s never renders old codes or reuses the cursor",
    async (field) => {
        if (field === "owner") cache.owner = "other";
        else cache.wrappedKey = { ...wrappedKey, header: "other" };
        session.syncedAt = now;
        request.mockResolvedValueOnce(Response.json({ diff: [] }));
        const render = vi.fn();
        expect(await popupCodes(render)).toMatchObject({ codes: [] });
        expect(render).not.toHaveBeenCalled();
        expect(request.mock.calls[0]?.[0]).toContain("sinceTime=0");
    },
);

test("an account with a newly created Auth key needs password unlock", async () => {
    session.authenticatorKey = { key: null, wrappedKey: null };
    Object.assign(cache, { wrappedKey: null, entities: [], sinceTime: 0 });
    request.mockResolvedValueOnce(Response.json(wrappedKey));
    expect(await popupCodes(vi.fn())).toBe("unlock");
    expect(memory.get().authSession).toBeUndefined();
    expect(local.get().authCache).toBeUndefined();
});

test("a response after lock cannot restore a session or replace the cache", async () => {
    request.mockImplementationOnce(() => {
        void memory.remove("authSession");
        return Promise.resolve(
            Response.json({
                diff: [{ ...entry, updatedAt: 8, isDeleted: true }],
            }),
        );
    });
    expect(await popupCodes(vi.fn())).toBe("unlock");
    expect(memory.get().authSession).toBeUndefined();
    expect(local.get().authCache).toEqual(cache);
});

test("401 invalidates access and records pending logout even with cached codes", async () => {
    const response = new Response(null, { status: 401 });
    Object.defineProperty(response, "url", {
        value: "https://example.org/authenticator/entity/diff",
    });
    request.mockResolvedValueOnce(response);
    await expect(popupCodes(vi.fn())).rejects.toThrow("HTTP 401");
    expect(local.get().logoutPending).toBe(true);
    expect(memory.get().authSession).toBeUndefined();
});

test("session expiry clears access even if the pending logout write fails", async () => {
    local.set.mockRejectedValueOnce(new Error("storage full"));
    await expireExtensionSession();
    expect(memory.get().authSession).toBeUndefined();
    expect(local.get().authCache).toBeUndefined();
    expect(logoutClearStateAgain).toHaveBeenCalledOnce();
});

test("an expired sign-in tab clears key material before making any request", async () => {
    expect(await finishExtensionSignIn("master")).toBe(false);
    expect(clearSessionStorage).toHaveBeenCalled();
    expect(request).not.toHaveBeenCalled();
});
