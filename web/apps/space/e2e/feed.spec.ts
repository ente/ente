import { expect, test } from "@playwright/test";
import {
    befriend,
    post,
    postPhotos,
    requestsOnReopen,
    signUp,
    switchBuild,
} from "./space";

test("Home fetches history once per friend when first opening several old posts", async ({
    page: bob,
    browser,
}) => {
    const alice = await browser.newPage();
    const eve = await browser.newPage();
    const b = await signUp(bob, "Bob");
    const a = await signUp(alice, "Alice");
    const e = await signUp(eve, "Eve");
    await befriend(alice, a, bob, b);
    await befriend(eve, e, bob, b);
    await switchBuild(bob);
    await post(alice, "First");
    await post(alice, "Second");
    await post(eve, "Third");
    await switchBuild(alice);
    await switchBuild(eve);
    const requests = await requestsOnReopen(bob);
    await expect(postPhotos(bob, "Alice")).toHaveCount(2);
    await expect(postPhotos(bob, "Eve")).toHaveCount(1);
    const histories = requests
        .filter((p) => p.endsWith("/versions"))
        .map((p) => p.split("/").at(-2));
    expect(histories.sort()).toEqual([a.spaceId, e.spaceId].sort());
    expect(requests.filter((p) => p.endsWith("/friends/shares"))).toHaveLength(
        1,
    );
    await alice.close();
    await eve.close();
});
