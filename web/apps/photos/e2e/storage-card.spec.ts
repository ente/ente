import { expect, test } from "../../../e2e/fixtures/test";

for (const [otherUsageGB, free] of [
    [89, "1 GB"],
    [70, "10 GB"],
    [91, "0 MB"],
] as const) {
    test(`shows ${free} free on the family member’s storage card`, async ({
        signedInPage: page,
    }) => {
        await page
            .getByRole("button", { name: "Continue with 10 GB plan" })
            .click();

        const gb = 1024 ** 3;
        await page.route("**/users/details/v2*", async (route) => {
            const response = await route.fetch();
            const details = (await response.json()) as { email: string };
            const usage = 10 * gb;
            const member = {
                id: "2",
                email: details.email,
                status: "ACCEPTED",
                usage,
                storageLimit: 20 * gb,
            };
            const admin = {
                id: "1",
                email: "admin@example.org",
                status: "SELF",
                usage: otherUsageGB * gb,
            };
            await route.fulfill({
                response,
                json: {
                    ...details,
                    usage,
                    storageBonus: 5 * gb,
                    familyData: { storage: 95 * gb, members: [admin, member] },
                },
            });
        });
        await page
            .getByRole("button", { name: "Settings", exact: true })
            .click();
        await expect(
            page.getByRole("heading", { name: "10 GB of 20 GB used" }),
        ).toBeVisible();
        await expect(
            page.getByText(`${free} free`, { exact: true }),
        ).toBeVisible();
    });
}
