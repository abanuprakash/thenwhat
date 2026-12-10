import { expect, test, type BrowserContext } from "@playwright/test";

/**
 * The admin's page for one person, and suspending and lifting. Needs the demo data server
 * (signed in as an admin), like the failure tests:
 *   npm run mock
 *   SUPABASE_URL=http://localhost:54321 SUPABASE_ANON_KEY=mock npm run dev
 *   MOCK=1 npx playwright test e2e/user-admin.spec.ts
 */

test.skip(!process.env.MOCK, "needs the demo data server (MOCK=1)");
// The mock keeps suspensions in memory, so the two projects mustn't suspend the same person at once.
test.describe.configure({ mode: "serial" });

async function signIn(context: BrowserContext) {
  const session = {
    access_token: "mock-access",
    token_type: "bearer",
    expires_in: 3600,
    expires_at: Math.floor(Date.now() / 1000) + 3600,
    refresh_token: "r",
    user: { id: "00000000-0000-4000-8000-000000000900" },
  };
  const url = new URL(test.info().project.use.baseURL ?? "http://localhost:3000");
  await context.addCookies([
    { name: "sb-localhost-auth-token", value: "base64-" + Buffer.from(JSON.stringify(session)).toString("base64url"), domain: url.hostname, path: "/" },
  ]);
}

test.beforeEach(async ({ context }) => signIn(context));

test("the people list links to a person's page with their account details", async ({ page }) => {
  await page.goto("/dashboard/users");
  await page.getByRole("link", { name: "@kai_ondo" }).first().click();
  await expect(page).toHaveURL(/\/dashboard\/users\/kai_ondo$/);
  await expect(page.getByText("kai@example.com")).toBeVisible();
  await expect(page.getByRole("heading", { name: /Sign-ins/i })).toBeVisible();
  await expect(page.getByText("Invited by")).toBeVisible();
});

test("an admin can't suspend themselves", async ({ page }) => {
  await page.goto("/dashboard/users/noemi_vance");
  await expect(page.getByRole("button", { name: /^Suspend @/ })).toHaveCount(0);
});

test("suspending asks first, shows the notice panel, and can be lifted", async ({ page }) => {
  test.skip(test.info().project.name === "mobile", "same flow; checked on desktop");
  await page.goto("/dashboard/users/kai_ondo");
  await page.getByLabel("Reason (they'll see this)").fill("Posting the same advert in every story");
  await page.getByRole("button", { name: "Suspend @kai_ondo" }).click();

  const dialog = page.locator("dialog[open]");
  await expect(dialog.getByText("They can still sign in and read")).toBeVisible();
  await dialog.getByRole("button", { name: "Suspend", exact: true }).click();

  await expect(page.getByRole("heading", { name: "Suspended", exact: true })).toBeVisible();
  await expect(page.getByText("Posting the same advert in every story").first()).toBeVisible();

  await page.goto("/dashboard/users?role=suspended");
  await expect(page.getByRole("link", { name: "@kai_ondo" }).first()).toBeVisible();

  await page.goto("/dashboard/users/kai_ondo");
  await page.getByRole("button", { name: "Lift suspension" }).click();
  await page.locator("dialog[open]").getByRole("button", { name: "Lift it" }).click();
  await expect(page.getByRole("heading", { name: "Suspended", exact: true })).toHaveCount(0);
});
