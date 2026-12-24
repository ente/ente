import type { Locator, Page } from "@playwright/test";
import path from "node:path";
import { createAccount, signUp } from "../../../e2e/fixtures/account";
import { expect, rendererURL, test } from "../../../e2e/fixtures/desktop";

test.describe.configure({ mode: "serial" });
test.use({ actionTimeout: 15_000 });

const groupPhoto = path.join(
    __dirname,
    "../../../../infra/ml/playground/data/people.jpeg",
);

let page: Page;
let people: Locator;
let peopleCount = 0;

const ignoreDialog = (title: string | RegExp) =>
    page.getByRole("dialog").filter({ hasText: title });

const expectPeopleCount = async (count: number) => {
    await expect(people).toHaveCount(count);
    await expect(
        page.getByText(count === 1 ? "1 person" : `${count} people`, {
            exact: true,
        }),
    ).toBeVisible();
};

const confirmIgnore = async (title: string) => {
    const dialog = ignoreDialog(title);
    await dialog.getByRole("button", { name: "Ignore", exact: true }).click();
    await expect(dialog).toBeHidden();
};

test.beforeAll(async ({ desktopPage }) => {
    page = desktopPage;
    await signUp(page, createAccount(), rendererURL("/signup"));
    await page
        .getByRole("button", { name: "Continue with 10 GB plan" })
        .click();
    await expect(page).toHaveURL(/\/gallery$/);

    await page.getByRole("button", { name: "Upload", exact: true }).click();
    const chooser = page.waitForEvent("filechooser");
    await page.getByRole("button", { name: "Files", exact: true }).click();
    await (await chooser).setFiles(groupPhoto);
    const uploadAlbum = page
        .getByRole("dialog")
        .filter({ has: page.getByText("Upload to album", { exact: true }) });
    await uploadAlbum.getByRole("button", { name: /^Uncategorized\b/ }).click();
    await expect(
        page.getByText("Upload complete", { exact: true }),
    ).toBeVisible({ timeout: 60_000 });

    await page.getByRole("button", { name: "People", exact: true }).click();
    const consent = page.getByRole("dialog", { name: "Machine learning" });
    await consent
        .getByRole("checkbox", {
            name: "I understand, and wish to enable machine learning",
        })
        .check();
    await consent
        .getByRole("button", { name: "Enable machine learning" })
        .click();
    await expect(consent).toBeHidden();

    people = page.getByRole("button", { name: / \d+ photos?$/ });
    await expect
        .poll(() => people.count(), { timeout: 480_000, intervals: [2_000] })
        .toBeGreaterThanOrEqual(6);
    peopleCount = await people.count();
    await expectPeopleCount(peopleCount);
});

test("ignores an unnamed person from the context menu", async () => {
    await people.first().click({ button: "right" });
    await page.getByRole("menuitem", { name: "Ignore", exact: true }).click();
    await confirmIgnore("Ignore person?");

    await expectPeopleCount(--peopleCount);
});

test("ignores a named person from the context menu", async () => {
    await people.first().click({ button: "right" });
    await page.getByRole("menuitem", { name: "Add a name" }).click();
    const newPerson = page.getByRole("dialog", { name: "New person" });
    await newPerson.getByRole("textbox", { name: "Add name" }).fill("Alice");
    await newPerson.getByRole("button", { name: "Add", exact: true }).click();
    await expect(newPerson).toBeHidden();
    await expect(page.getByRole("heading", { name: "Alice" })).toBeVisible();
    await page.getByRole("button", { name: "Go back" }).click();
    const alice = page.getByRole("button", { name: /^Alice\b/ });
    await expect(people).toHaveCount(1);
    await expect(people).toHaveAccessibleName("Alice 1 photo");
    await expect(alice).toHaveCount(2);
    await expect(
        page.getByRole("button", { name: "Show more faces" }),
    ).toBeVisible();

    await people.first().click({ button: "right" });
    const menu = page.getByRole("menu");
    await expect(
        menu.getByRole("menuitem", { name: "Rename", exact: true }),
    ).toBeVisible();
    await menu.getByRole("menuitem", { name: "Ignore", exact: true }).click();
    await confirmIgnore("Ignore person?");

    await expect(alice).toHaveCount(0);
    await expectPeopleCount(--peopleCount);
});

test("ignores selected people from the header", async () => {
    await people.nth(0).click({ modifiers: ["ControlOrMeta"] });
    await people.nth(1).click({ modifiers: ["ControlOrMeta"] });
    await expect(page.getByText("2 selected", { exact: true })).toBeVisible();
    await expect(people.nth(0)).toHaveAttribute("aria-pressed", "true");
    await expect(people.nth(1)).toHaveAttribute("aria-pressed", "true");
    await expect(people.nth(2)).toHaveAttribute("aria-pressed", "false");

    await page.getByRole("button", { name: "Ignore 2 people" }).click();
    await confirmIgnore("Ignore 2 people?");

    await expectPeopleCount((peopleCount -= 2));
    await expect(people.first()).not.toHaveAttribute("aria-pressed");
});

test("ignores selected people from the context menu", async () => {
    await people.nth(0).click({ modifiers: ["ControlOrMeta"] });
    await people.nth(1).click({ modifiers: ["ControlOrMeta"] });
    await people.nth(1).click({ button: "right" });
    await page.getByRole("menuitem", { name: "Ignore 2 people" }).click();
    await confirmIgnore("Ignore 2 people?");

    await expectPeopleCount((peopleCount -= 2));

    await page.reload();
    await page.getByRole("button", { name: "People", exact: true }).click();
    await expectPeopleCount(peopleCount);
});
