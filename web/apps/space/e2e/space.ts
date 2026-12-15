import { expect, type Page, type Request } from "@playwright/test";
import type { SpaceKeyResponse } from "ente-space-wasm";
import { randomUUID } from "node:crypto";
import { createAccount, type Account } from "../../../e2e/fixtures/account";

export const button = (page: Page, name: string) =>
    page.getByRole("button", { name, exact: true });

export const reopen = async (page: Page) => {
    const ready = page
        .waitForResponse((r) => new URL(r.url()).pathname.endsWith("/feed"))
        .then(() => page.waitForResponse("**/spaces/*/friends"));
    await page.goto("/app");
    expect((await ready).ok()).toBe(true);
};

interface Session {
    ownedSpaces: SpaceKeyResponse[];
}

export const savedSpace = (page: Page) =>
    page.evaluate(() => {
        const session = JSON.parse(
            localStorage.getItem("spaceBrowserSession") ?? "null",
        ) as Session | null;
        const space = session?.ownedSpaces[0];
        if (!space) return undefined;
        const { spaceId, keyVersion, pqEncryptedSecretKey } = space;
        return { spaceId, keyVersion, pqEncryptedSecretKey };
    });

const credentials = async (page: Page, account: Account) => {
    await page
        .getByPlaceholder("Enter your email", { exact: true })
        .fill(account.email);
    await page
        .getByPlaceholder("Enter your password", { exact: true })
        .fill(account.password);
};

const verify = async (page: Page) => {
    await page
        .getByLabel("Verification code", { exact: true })
        .fill(process.env.ENTE_TEST_EMAIL_CODE!);
    await button(page, "Verify").click();
};

export const signUp = async (
    page: Page,
    name: string,
    inviter?: { username: string },
) => {
    const account = createAccount();
    const username = "space" + randomUUID().slice(0, 8);
    if (inviter) {
        const link = "/" + inviter.username;
        await page.route(link, (route) =>
            route.continue({
                url: new URL("/profile-link.html", route.request().url()).href,
            }),
        );
        await page.goto(link);
        await button(page, "Add Friend").click();
        await button(page, "Create an Ente account").click();
    } else {
        await page.goto("/signup");
    }
    await credentials(page, account);
    await page
        .getByPlaceholder("Re-enter your password", { exact: true })
        .fill(account.password);
    await page.getByRole("checkbox").check();
    await button(page, "Create an account").click();
    await verify(page);
    await page.getByPlaceholder("username", { exact: true }).fill(username);
    await page.getByPlaceholder("Name", { exact: true }).fill(name);
    await button(page, "Next").click();
    const created = page.waitForResponse(
        (r) =>
            r.url().endsWith("/account/space") &&
            r.request().method() === "POST",
    );
    const firstHome = page.waitForResponse("**/spaces/*/friends");
    await button(page, "Skip for now").click();
    const response = await created;
    expect(response.ok()).toBe(true);
    const { spaceId, pqEncryptedSecretKey } =
        (await response.json()) as SpaceKeyResponse;
    await expect(page).toHaveURL(/\/app\/?$/);
    expect((await firstHome).ok()).toBe(true);
    await expect
        .poll(async () => (await savedSpace(page))?.spaceId)
        .toBe(spaceId);
    return { account, username, name, spaceId, pqEncryptedSecretKey };
};

export type Person = Awaited<ReturnType<typeof signUp>>;

export const signIn = async (page: Page, { account }: Person) => {
    await page.goto("/login");
    await credentials(page, account);
    await button(page, "Continue").click();
    await page.waitForURL(/\/(verify|app)\b/);
    if (new URL(page.url()).pathname === "/verify") await verify(page);
    await expect(page).toHaveURL(/\/app\/?$/);
};

export const signOut = async (page: Page) => {
    await button(page, "Profile").click();
    await button(page, "Settings").click();
    await button(page, "Logout").click();
    await button(page, "Yes, logout").click();
    await expect(page).toHaveURL("/");
};

export const switchBuild = async (page: Page) => {
    const origin = new URL(page.url()).origin;
    await page.route(origin + "/**", (route) => {
        const url = new URL(route.request().url());
        url.pathname = "/cutoff" + url.pathname;
        return route.continue({ url: url.href });
    });
    await reopen(page);
    await expect.poll(async () => (await savedSpace(page))?.keyVersion).toBe(2);
};

export const staleSession = (page: Page) =>
    page.addInitScript(() => {
        const session = JSON.parse(
            localStorage.getItem("spaceBrowserSession")!,
        ) as Session;
        delete session.ownedSpaces[0]!.pqEncryptedSecretKey;
        localStorage.setItem("spaceBrowserSession", JSON.stringify(session));
    });

export const accept = async (page: Page, from: Person) => {
    await page.getByRole("link", { name: "Friends" }).click();
    await button(page, "Friend request from @" + from.username).press("Enter");
    const accepted = page.waitForResponse("**/friends/requests/*/confirm");
    await button(page, "Accept").click();
    expect((await accepted).ok()).toBe(true);
    await page.getByRole("link", { name: "Home" }).click();
};

export const befriend = async (
    alice: Page,
    a: Person,
    bob: Page,
    b: Person,
) => {
    await alice.getByRole("link", { name: "Friends" }).click();
    await button(alice, "Add friend").click();
    await alice.getByLabel("Friend's username").fill(b.username);
    const requested = alice.waitForResponse("**/friends/add");
    await button(alice, "Send friend request").click();
    expect((await requested).ok()).toBe(true);
    await accept(bob, a);
};

const photo = "apps/space/public/images/default-cover-image.jpg";

export const post = async (page: Page, caption: string) => {
    const picker = page.waitForEvent("filechooser");
    await page
        .getByRole("navigation", { name: "Main navigation" })
        .getByRole("button", { name: "Post", exact: true })
        .click();
    await (await picker).setFiles(photo);
    await page.getByPlaceholder("Add a caption...").fill(caption);
    const created = page.waitForResponse(
        (r) => r.url().endsWith("/posts") && r.request().method() === "POST",
    );
    await page
        .getByRole("dialog")
        .getByRole("button", { name: "Post", exact: true })
        .click();
    const response = await created;
    expect(response.ok()).toBe(true);
    const { keyVersion } = response.request().postDataJSON() as {
        keyVersion: number;
    };
    return keyVersion;
};

export const conversation = async (page: Page, person: Person) => {
    await page.getByRole("link", { name: /^Messages/ }).click();
    const thread = (name: string) =>
        page.getByRole("button", { name: "Open conversation with " + name });
    await thread(person.name).or(thread(person.username)).click();
    await expect(page.getByPlaceholder("Message...")).toBeVisible();
};

export const message = async (page: Page, person: Person, text: string) => {
    await conversation(page, person);
    await page.getByPlaceholder("Message...").fill(text);
    const sent = page.waitForResponse(
        (r) => r.url().endsWith("/messages") && r.request().method() === "POST",
    );
    await button(page, "Send message").click();
    const response = await sent;
    expect(response.ok()).toBe(true);
    const { senderEncryptedMessageKey } = response.request().postDataJSON() as {
        senderEncryptedMessageKey: string;
    };
    return Buffer.from(senderEncryptedMessageKey, "base64").length;
};

export const leaveConversation = async (page: Page) => {
    await button(page, "Back").click();
    await page.getByRole("link", { name: "Home" }).click();
};

export const profileSave = (page: Page) =>
    page.waitForResponse(
        (r) => r.url().endsWith("/profile") && r.request().method() === "POST",
    );

export const changePicture = async (page: Page) => {
    await button(page, "Profile").click();
    await button(page, "Open profile picture").click();
    const picker = page.waitForEvent("filechooser");
    await button(page, "Change profile picture").click();
    await (await picker).setFiles(photo);
    await expect(button(page, "Done")).toBeEnabled();
};

export const postPhotos = (page: Page, author: string) =>
    page.getByRole("img", { name: new RegExp(`^${author} post( \\d+)?$`) });

export const requestsDuring = async (
    page: Page,
    action: () => Promise<unknown>,
) => {
    const requests: string[] = [];
    const record = (r: Request) => {
        if (r.method() !== "OPTIONS") requests.push(new URL(r.url()).pathname);
    };
    page.on("request", record);
    await action();
    page.off("request", record);
    return requests;
};

export const requestsOnReopen = async (page: Page) => {
    const requests = await requestsDuring(page, () => reopen(page));
    expect(requests.filter((p) => p.endsWith("/feed"))).toHaveLength(1);
    return requests;
};

export const keyRequests = (requests: string[]) =>
    requests.filter((p) =>
        /\/(account\/space|pq-key|rotate|shares\/refresh)$/.test(p),
    );
