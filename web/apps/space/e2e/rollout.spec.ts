import { expect, test, type Page } from "@playwright/test";
import {
    befriend,
    button,
    conversation,
    keyRequests,
    leaveConversation,
    message,
    post,
    postPhotos,
    reopen,
    requestsDuring,
    requestsOnReopen,
    savedSpace,
    signIn,
    signOut,
    signUp,
    switchBuild,
} from "./space";

const enrollment = "**/spaces/*/pq-key";

const signUpThroughOlderMuseum = async (page: Page) => {
    await page.route(enrollment, (route) => route.fulfill({ status: 404 }));
    await page.route("**/account/space", async (route) => {
        if (route.request().method() !== "POST") return route.continue();
        const payload = route.request().postDataJSON() as Record<
            string,
            unknown
        >;
        delete payload.pqPublicKey;
        delete payload.pqEncryptedSecretKey;
        await route.continue({ postData: JSON.stringify(payload) });
    });
    const alice = await signUp(page, "Alice");
    expect(alice.pqEncryptedSecretKey).toBeFalsy();
    expect(!!(await savedSpace(page))?.pqEncryptedSecretKey).toBe(false);
    await page.unroute("**/account/space");
    await page.unroute(enrollment);
    return alice;
};

test("signing up through an older Museum does not lose the sender's copy of a DM", async ({
    page: alice,
    browser,
}) => {
    const bob = await browser.newPage();
    const b = await signUp(bob, "Bob");
    const a = await signUpThroughOlderMuseum(alice);
    const registered = alice.waitForResponse(enrollment);
    await befriend(alice, a, bob, b);
    expect((await registered).ok()).toBe(true);
    expect(await message(alice, b, "Keep my copy")).toBe(1168);
    await conversation(bob, a);
    await expect(bob.getByText("Keep my copy", { exact: true })).toBeVisible();
    await leaveConversation(alice);
    await signOut(alice);
    await signIn(alice, a);
    await conversation(alice, b);
    await expect(
        alice.getByText("Keep my copy", { exact: true }),
    ).toBeVisible();
    await bob.close();
});

test("a Space signed up through an older Museum gets its key pair at its next open, once", async ({
    page,
}) => {
    const alice = await signUpThroughOlderMuseum(page);
    expect(keyRequests(await requestsOnReopen(page))).toEqual([
        `/spaces/${alice.spaceId}/pq-key`,
    ]);
    expect(keyRequests(await requestsOnReopen(page))).toEqual([]);
    await post(page, "From before");
    await signOut(page);
    const requests = await requestsDuring(page, async () => {
        const opened = page.waitForResponse("**/spaces/*/friends");
        await signIn(page, alice);
        await opened;
    });
    expect(keyRequests(requests)).toEqual(["/account/space"]);
    await expect(postPhotos(page, "Alice")).toHaveCount(1);
});

test("Home fetches the friends’ keys once while waiting for a missing key", async ({
    page: bob,
    browser,
}) => {
    const alice = await browser.newPage();
    const b = await signUp(bob, "Bob");
    const a = await signUp(alice, "Alice");
    await befriend(alice, a, bob, b);
    await switchBuild(bob);
    await alice.route("**/friends/shares/refresh", (route) =>
        route.fulfill({ status: 503 }),
    );
    await switchBuild(alice);
    expect(await post(alice, "Waiting for delivery")).toBe(2);
    const requests = await requestsOnReopen(bob);
    await expect(button(bob, "Post unavailable")).toBeVisible();
    expect(requests.filter((p) => p.endsWith("/friends/shares"))).toHaveLength(
        1,
    );
    await alice.unroute("**/friends/shares/refresh");
    const delivered = alice.waitForResponse("**/friends/shares/refresh");
    await reopen(alice);
    expect((await delivered).ok()).toBe(true);
    await reopen(bob);
    await expect(postPhotos(bob, "Alice")).toHaveCount(1);
    await alice.close();
});
