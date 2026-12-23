import { expect, test } from "@playwright/test";
import type { SpaceKeyResponse } from "ente-space-wasm";
import {
    keyRequests,
    requestsOnReopen,
    savedSpace,
    signIn,
    signOut,
    signUp,
    staleSession,
} from "./space";

test("signup saves Museum's key and reopening needs no key requests", async ({
    page,
}) => {
    const alice = await signUp(page, "Alice");
    expect(alice.pqEncryptedSecretKey).toBeTruthy();
    const identity = async () => (await savedSpace(page))?.pqEncryptedSecretKey;
    await expect.poll(identity).toBe(alice.pqEncryptedSecretKey);
    const requests = await requestsOnReopen(page);
    expect(requests.filter((p) => p.endsWith("/friends"))).toHaveLength(1);
    expect(keyRequests(requests)).toEqual([]);
    await signOut(page);
    await signIn(page, alice);
    await expect.poll(identity).toBe(alice.pqEncryptedSecretKey);
});

test("an older browser recovers Museum's key even after losing the first reply", async ({
    page,
}) => {
    const alice = await signUp(page, "Alice");
    expect(alice.pqEncryptedSecretKey).toBeTruthy();
    const oldSession = await staleSession(page);
    const enrollment = "**/spaces/*/pq-key";
    const dropped = page.waitForEvent("requestfailed", (r) =>
        r.url().endsWith("/pq-key"),
    );
    await page.route(
        enrollment,
        async (route) => {
            const response = await route.fetch();
            expect(response.ok()).toBe(true);
            await route.abort();
        },
        { times: 1 },
    );
    await page.goto("/app");
    await dropped;
    await oldSession.dispose();
    const retry = page.waitForResponse(enrollment);
    await page.goto("/app");
    const response = await retry;
    expect(response.ok()).toBe(true);
    const stored = (await response.json()) as SpaceKeyResponse;
    expect(stored.pqEncryptedSecretKey).toBe(alice.pqEncryptedSecretKey);
    await expect
        .poll(async () => (await savedSpace(page))?.pqEncryptedSecretKey)
        .toBe(alice.pqEncryptedSecretKey);
    const requests = await requestsOnReopen(page);
    expect(requests.filter((p) => p.endsWith("/pq-key"))).toEqual([]);
});
