import { expect, test, type Page } from "@playwright/test";
import type { UpdateSpaceProfileResponse } from "ente-space-wasm";
import {
    befriend,
    button,
    changePicture,
    conversation,
    leaveConversation,
    message,
    post,
    postPhotos,
    profileSave,
    reopen,
    signIn,
    signOut,
    signUp,
    staleSession,
    switchBuild,
} from "./space";

const expectBothPhotos = async (bob: Page) => {
    const photos = postPhotos(bob, "Alice");
    await expect(photos).toHaveCount(2);
    for (const image of await photos.all()) {
        await image.scrollIntoViewIfNeeded();
        await expect
            .poll(() =>
                image.evaluate((el) => (el as HTMLImageElement).naturalWidth),
            )
            .toBeGreaterThan(0);
    }
};

test("Bob catches up in the same tab when Alice receives his PQ key", async ({
    browser,
    page: alice,
}) => {
    const bob = await browser.newPage();
    const a = await signUp(alice, "Alice");
    const b = await signUp(bob, "Bob");
    await befriend(alice, a, bob, b);
    const friends = `**/spaces/${a.spaceId}/friends`;
    await alice.route(friends, async (route) => {
        const response = await route.fetch();
        const entries = (await response.json()) as {
            friend: { spaceId: string; pqPublicKey?: string };
        }[];
        for (const { friend } of entries) {
            if (friend.spaceId === b.spaceId) delete friend.pqPublicKey;
        }
        await route.fulfill({ response, json: entries });
    });
    expect(await post(alice, "Before the switch")).toBe(1);
    expect(await message(alice, b, "Old message")).toBe(80);
    await switchBuild(alice);
    await conversation(alice, b);
    const draft = alice.getByPlaceholder("Message...");
    await draft.fill("New message");
    await button(alice, "Send message").click();
    await expect(
        alice.getByText(`Ask @${b.username} to open Space, then try again.`),
    ).toBeVisible();
    await expect(draft).toHaveValue("New message");
    await button(alice, "Dismiss error").click();
    await leaveConversation(alice);
    expect(await post(alice, "After the switch")).toBe(2);

    const oldSession = await staleSession(bob);
    await switchBuild(bob);
    await oldSession.dispose();
    await expect(bob.getByRole("img", { name: / post( \d+)?$/ })).toHaveCount(
        1,
    );
    await expect(button(bob, "Post unavailable")).toBeVisible();

    await button(bob, "Profile").click();
    await expect(button(bob, "Open profile picture")).toBeVisible();
    await alice.unroute(friends);
    const delivered = alice.waitForResponse("**/friends/shares/refresh");
    await reopen(alice);
    expect((await delivered).ok()).toBe(true);
    const refresh = bob.waitForResponse("**/friends/shares");
    expect(await bob.goBack()).toBeNull();
    expect((await refresh).ok()).toBe(true);
    await expectBothPhotos(bob);
    expect(await message(alice, b, "New message")).toBe(1168);
    await signOut(bob);
    await signIn(bob, b);
    await expectBothPhotos(bob);
    await conversation(bob, a);
    await expect(bob.getByText("Old message", { exact: true })).toBeVisible();
    await expect(bob.getByText("New message", { exact: true })).toBeVisible();
    await bob.close();
});

test("a profile picture saved just before rotation opens on the other device", async ({
    page: phone,
    browser,
}) => {
    const alice = await signUp(phone, "Alice");
    await changePicture(phone);
    const save = profileSave(phone);
    await button(phone, "Done").click();
    const response = await save;
    expect(response.ok()).toBe(true);
    expect(
        ((await response.json()) as UpdateSpaceProfileResponse).avatar
            ?.keyVersion,
    ).toBe(1);
    const laptop = await browser.newPage();
    await signIn(laptop, alice);
    await switchBuild(laptop);
    await button(laptop, "Profile").click();
    await button(laptop, "Open profile picture").click();
    await expect(laptop.locator('main img[src^="blob:"]')).toBeVisible();
    await laptop.close();
});

test("recovering a missing identity also restores posts in the running tab", async ({
    page: bob,
    browser,
}) => {
    const alice = await browser.newPage();
    const a = await signUp(alice, "Alice");
    const b = await signUp(bob, "Bob");
    await befriend(alice, a, bob, b);
    await post(alice, "Before the switch");
    await switchBuild(alice);
    await post(alice, "After the switch");

    const older = await staleSession(bob);
    await bob.route(
        "**/spaces/*/pq-key",
        (route) => route.fulfill({ status: 503 }),
        { times: 1 },
    );
    await reopen(bob);
    await older.dispose();
    await expect(button(bob, "Post unavailable")).toHaveCount(2);

    const opened = await bob.evaluate(() => performance.timeOrigin);
    expect(await message(bob, a, "Back online")).toBe(1168);
    await leaveConversation(bob);
    await expectBothPhotos(bob);
    expect(await bob.evaluate(() => performance.timeOrigin)).toBe(opened);
    await alice.close();
});

test("Home recovers the keys from another device after enrollment fails", async ({
    page: laptop,
    browser,
}) => {
    const bob = await browser.newPage();
    const a = await signUp(laptop, "Alice");
    const b = await signUp(bob, "Bob");
    await befriend(laptop, a, bob, b);

    const phone = await browser.newPage();
    await signIn(phone, a);
    await switchBuild(phone);
    await post(phone, "From my phone");
    await switchBuild(bob);
    await post(bob, "From Bob");
    expect(await message(phone, b, "Sent from my phone")).toBe(1168);
    await phone.close();

    const older = await staleSession(laptop);
    await laptop.route(
        "**/spaces/*/pq-key",
        (route) => route.fulfill({ status: 503 }),
        { times: 1 },
    );
    await switchBuild(laptop);
    await older.dispose();
    await expect(postPhotos(laptop, "Alice")).toHaveCount(1);

    expect(await message(laptop, b, "Sent from my laptop")).toBe(1168);
    await expect(
        laptop.getByText("Sent from my phone", { exact: true }),
    ).toBeVisible();
    await leaveConversation(laptop);
    await expect(postPhotos(laptop, "Bob")).toHaveCount(1);
    await bob.close();
});

test("losing the rotation response lets the owner resume without rotating again", async ({
    page: alice,
    browser,
}) => {
    const bob = await browser.newPage();
    const a = await signUp(alice, "Alice");
    const b = await signUp(bob, "Bob");
    await befriend(alice, a, bob, b);
    await post(alice, "Before the switch");
    let rotations = 0;
    await alice.route("**/spaces/*/rotate", async (route) => {
        rotations++;
        const response = await route.fetch();
        expect(response.ok()).toBe(true);
        await route.abort();
    });
    await switchBuild(alice);
    await reopen(alice);
    expect(await post(alice, "After the switch")).toBe(2);
    await reopen(bob);
    await expectBothPhotos(bob);
    expect(rotations).toBe(1);
    await bob.close();
});
