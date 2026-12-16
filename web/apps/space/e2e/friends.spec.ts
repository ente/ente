import { expect, test } from "@playwright/test";
import {
    accept,
    conversation,
    leaveConversation,
    message,
    post,
    postPhotos,
    signIn,
    signUp,
} from "./space";

test("friends through an invite link read each other, also after a fresh sign-in", async ({
    page: alice,
    browser,
}) => {
    const bob = await browser.newPage();
    const a = await signUp(alice, "Alice");
    const b = await signUp(bob, "Bob", a);
    await expect(
        bob.getByText("Friend request sent to @" + a.username),
    ).toBeVisible();
    await accept(alice, b);
    await post(alice, "From Alice");
    await post(bob, "From Bob");
    await message(alice, b, "Hello Bob");
    await message(bob, a, "Hello Alice");
    await leaveConversation(alice);
    await expect(postPhotos(alice, "Bob")).toHaveCount(1);
    await conversation(alice, b);
    await expect(alice.getByText("Hello Alice", { exact: true })).toBeVisible();
    await bob.close();

    const fresh = await browser.newPage();
    await signIn(fresh, b);
    await expect(postPhotos(fresh, "Alice")).toHaveCount(1);
    await expect(postPhotos(fresh, "Bob")).toHaveCount(1);
    await conversation(fresh, a);
    await expect(fresh.getByText("Hello Alice", { exact: true })).toBeVisible();
    await expect(fresh.getByText("Hello Bob", { exact: true })).toBeVisible();
    await fresh.close();
});
