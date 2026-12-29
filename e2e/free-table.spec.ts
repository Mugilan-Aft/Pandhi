import { expect, test } from "@playwright/test";

import {
  testDb,
  ensureOpenShift,
  openFloorMap,
  printAndPay,
  signInStaff,
} from "./helpers";
import { e2eEnv, NO_TEST_BRANCH } from "./test-env";

const local = e2eEnv();

test.describe("freeing tables from the floor dialog", () => {
  test.skip(!local, NO_TEST_BRANCH);

  test("handles empty bills, bill requests, and settle-and-free with audit events", async ({
    page,
  }) => {
    await page.addInitScript(() => {
      window.print = () => {};
    });

    await signInStaff(page, "cashier.harbour@example.test", "Point of sale");
    await ensureOpenShift(page);
    await page.goto("/pos");
    await openFloorMap(page);

    const h3Button = page.getByRole("button", { name: /^H3, / });
    await expect(h3Button).toBeVisible();
    await h3Button.click();

    const h3Dialog = page.getByRole("dialog", { name: /^H3\b/ });
    await expect(h3Dialog).toBeVisible();

    // One summary line; no status legend or banner inside the dialog.
    await expect(h3Dialog.getByText("Statuses:")).toHaveCount(0);
    await expect(
      h3Dialog.getByText("No open bill on this table."),
    ).toBeVisible();

    // 1. Open an empty bill -> Cancel empty bill -> Free.
    await h3Dialog.getByRole("button", { name: "Open bill" }).click();
    await expect(
      h3Dialog.getByText(/^Bill HC\/\d{4}-\d{2}\/\d{6} · 0 items · /),
    ).toBeVisible();
    await expect(
      h3Dialog.getByRole("button", { name: "Cancel empty bill" }),
    ).toBeVisible();
    await expect(
      h3Dialog.getByRole("button", { name: "Settle and free" }),
    ).toHaveCount(0);

    await h3Dialog.getByRole("button", { name: "Cancel empty bill" }).click();
    await expect(
      h3Dialog.getByText("No open bill on this table."),
    ).toBeVisible();

    // 3. Open bill with an item -> Bill requested -> Clear bill request -> Settle and free.
    await h3Dialog.getByRole("button", { name: "Open bill" }).click();
    await h3Dialog.getByRole("button", { name: "Add", exact: true }).click();
    await expect(
      h3Dialog.getByText(/^Bill HC\/\d{4}-\d{2}\/\d{6} · 1 item · /),
    ).toBeVisible();
    await expect(
      h3Dialog.getByRole("button", { name: "Cancel empty bill" }),
    ).toHaveCount(0);
    await expect(
      h3Dialog.getByRole("button", { name: "Settle and free" }),
    ).toBeVisible();

    const billNoMatch = (
      (await h3Dialog
        .getByText(/^HC\/\d{4}-\d{2}\/\d{6}/)
        .first()
        .textContent()) ?? ""
    ).match(/HC\/\d{4}-\d{2}\/\d{6}/);
    const activeBillNo = billNoMatch?.[0] ?? "";
    expect(activeBillNo).toMatch(/^HC\/\d{4}-\d{2}\/\d{6}$/);

    // Trigger guest bill_requested via QR RPC to test Clear bill request in dialog.
    const admin = testDb();
    const { data: h3Row } = await admin
      .from("dining_tables")
      .select("id, qr_token")
      .eq("name", "H3")
      .single();
    expect(h3Row?.qr_token).toBeTruthy();

    await admin.schema("app").rpc("request_bill", {
      p_qr_token: h3Row?.qr_token ?? "",
    });

    await h3Dialog.getByRole("button", { name: "Close" }).first().click();
    await expect(
      page.getByRole("button", { name: "H3, Bill requested" }),
    ).toBeVisible();
    await page.getByRole("button", { name: "H3, Bill requested" }).click();

    await expect(
      h3Dialog.getByText(`Bill requested on ${activeBillNo}`),
    ).toBeVisible();
    await h3Dialog.getByRole("button", { name: "Clear bill request" }).click();
    await expect(
      h3Dialog.getByText(`Open bill ${activeBillNo}, 1 item`),
    ).toBeVisible();

    // Settle and free opens existing payment flow and frees H3 on settlement.
    await h3Dialog.getByRole("button", { name: "Settle and free" }).click();
    const payDialog = page.getByRole("dialog", {
      name: `Settle bill ${activeBillNo}`,
    });
    await expect(payDialog).toBeVisible();
    // Empty "Amount received" is exact cash.
    await expect(
      payDialog.getByRole("button", { name: "Print bill (Enter)" }),
    ).toBeVisible();
    await printAndPay(page);

    await expect(
      page.getByRole("dialog", { name: "Order complete" }),
    ).toBeVisible();
    await page.getByRole("button", { name: "New order (Enter)" }).click();

    await openFloorMap(page);
    await expect(page.getByRole("button", { name: "H3, Free" })).toBeVisible();

    // Verify audit events were recorded for every transition.
    const { data: billRecord } = await admin
      .from("bills")
      .select("id")
      .eq("bill_no", activeBillNo)
      .single();

    const { data: events } = await admin
      .from("bill_events")
      .select("action, bill_id, table_id, handled_at")
      .or(`table_id.eq.${h3Row?.id ?? ""},bill_id.eq.${billRecord?.id ?? ""}`);
    const actions = new Set((events ?? []).map((event) => event.action));
    expect(actions.has("empty_bill_cancelled")).toBe(true);
    expect(actions.has("bill_request_cleared")).toBe(true);
    expect(actions.has("settled")).toBe(true);
  });
});
