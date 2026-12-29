# POS redesign — zip analysis + prompt set

## Context

The owner wants the staff POS rebuilt to match the "Resto POS" case-study UI (WhatsApp Image 2026-12-01 at 7.07.57 PM.jpeg in Downloads; full-res copies will be added). They also want:

- a single large checkout popup (bill summary on the left, Cash / UPI / Card plus a two-way "Split payment" on the right), then auto-print and a "New order" popup
- a customer added while billing
- no product variants
- order type asked at billing (AC / Non-AC / Takeaway), not shown as tabs
- tables, QR and reservations only in the AC room, with separate AC prices

The deliverable is a set of prompts, one per branch, executed in order. On approval, save the prompts below verbatim to `docs/prompts/2026-12-pos-redesign.md`. No code changes in this step.

Decisions confirmed with the user:

- Reference: Resto POS. The user will add full-res screenshots.
- Split payment: exactly two tenders.
- Order type in the popup: **AC (pick table) / Non-AC (no table) / Takeaway**. Delivery and Aggregator are hidden from the POS; aggregator webhooks keep working.
- **The AC room has its own prices**, computed in Postgres.

## Analysis of `restaurant-pos-main.zip`

- It is an **older snapshot of this same repo**, not a new design source. 19 files differ from the working tree; local is ahead.
  - Local has `receipt-format.ts`, its test, `receipt.css` and `e2e/bill-print.spec.ts`. The zip still has `src/lib/pos/print-settings.ts`, which was deleted locally.
  - **Do not restore anything from the zip.**
- The zip's `docs/design-reference/*.png` are the _Green Grounds_ (forest/cream) refs. They are **not** the Resto POS look, so they will be superseded.
- `.opencode/improver/project-notes.md` notes:
  - never run `pnpm build` while `next dev` is running, because they share `.next`
  - lint debt (`set-state-in-effect`) in `register.tsx`
  - two migrations had drifted on the hosted DB
- `ci.yml` started a local database container. That was fine in CI only; locally the AGENTS.md rule (hosted DB only) still applies.
- `docs/design-spec.md` is empty.

### Code problems found (feed into the prompts)

- `src/app/(staff)/pos/register.tsx` is a **3,470-line monolith**:
  - a two-step checkout dialog (review → pay, lines 2813–3374)
  - a tender cap of 2, implemented as "Payment 1 / Payment 2" rows (1241–1273)
  - auto-print only for a single cash tender (1467), plus a manual "Print bill" button (3442)
- **Money rule violation:** the Tax row sums `cgst+sgst+igst` in TS (`register.tsx:2932–2936`).
- **Bug:** with `bill_by_counter`, `takePayment` settles only the first bill against the full quote total (around line 1417). It will fail with "Payments must equal the bill total".
- Server support already exists:
  - `settle_bill` takes a jsonb tender array of 1–8 tenders
  - `payment_remainder` and `tender_result` RPCs compute remaining and change
  - `find_or_create_customer` and `attach_customer_to_open_bill`
  - `preview_bill` handles quotes
- Variants:
  - price lives only on `menu_item_variants`
  - `snapshot_lines` requires `variant_id`
  - the admin "remove variant" X never deactivates anything in the DB
  - the admin picks the primary variant by **name** while the POS picks it by `sort_order`
- Tables: there is no AC/Non-AC concept anywhere.
  - every table has a QR token
  - `place_order` requires a table for dine-in
  - price lists are unique per `(restaurant, order_type)`

## Prompt set

**Shared preamble — paste at the top of every prompt:**

> Follow AGENTS.md exactly. Money is integer paise computed only in Postgres; the UI shows server numbers and quotes through RPCs. Write multi-step changes as single-transaction RPCs. Every new table or column is scoped by `restaurant_id` with RLS through `current_restaurant_id()`. No hard deletes on financial tables. Use Astryx first: run `pnpm exec astryx component <Name>` before using a component; no raw div, hex or px. Regenerate the database types after migrations, and push migrations to the hosted DB from `.env` (no Docker or local database). Read `node_modules/next/dist/docs/` before Next-specific code. Never run `pnpm build` while `next dev` is running. Before you finish, all of these pass: lint, typecheck, vitest, pgTAP for the SQL touched, the Playwright flows touched, and `astryx doctor --built`. Work on a new branch, in small commits. Do not import from `_reference/` or from `restaurant-pos-main.zip`.

### Prompt 0: Baseline and references (branch `chore/baseline-resto-refs`)

> The working tree on `main` has uncommitted work: receipt format, restaurant profile, removal of the printer page, and migration `20261201120000_restaurant_profile_and_receipt.sql`.
>
> 1. Verify that work: typecheck, vitest, pgTAP `receipt_profile.sql`, `e2e/bill-print.spec.ts`. Commit it on its own branch.
> 2. Create `docs/design-reference/resto/` with the full-res screenshots I put there: home, add-customer, select-tables, hold-order, offline-order, payments. Move the old Green Grounds refs into `docs/design-reference/legacy/`.
> 3. Write `docs/design-spec.md`, measured from the Resto refs, covering:
>    - palette: white surfaces, light-grey page, orange primary, green confirm/pay, red destructive
>    - type scale, radii, spacing
>    - layout: left icon rail, top bar with search and actions, category chips, 4-column dish grid with round photos, right order panel with "Payable amount" and Hold (orange) + Continue (green) buttons
>    - the payment screen: bill summary left; right side has Payable amount + customer, Cash | Other modes tabs, amount field, keypad
>      Use our own restaurant name and logo, never "Resto POS" or its photos.

### Prompt 1: Theme and staff shell (branch `feat/ui-resto-theme`)

> Using `docs/design-spec.md`, change the Astryx theme with the experimental theme editor (`editor set restaurant …`), not hand-edited CSS.
>
> - Change `staffPalette` in `src/themes/restaurant.ts` to the Resto palette: orange primary, green success/confirm.
> - Rebuild `src/app/(staff)/staff-shell.tsx` as a left icon rail (icon plus a small label, active item in an orange tint) and a top bar (logo, search via `staff-search.tsx`, notifications, cashier chip).
> - Keep the role-based nav from `src/lib/auth/nav.ts`.
> - Check the result with `editor show --png` and open the PNGs.
> - Update `src/themes/restaurant.test.ts` and `no-hex.test.ts`.
> - It must work at 1366×768 and on a 10-inch tablet, with full keyboard navigation and status never shown by colour alone.

### Prompt 2: POS home layout + split the register (branch `refactor/pos-register-split`)

> Split `src/app/(staff)/pos/register.tsx` (3.4k lines) into focused modules under `src/app/(staff)/pos/register/`:
>
> - `catalog.tsx`, with category chips and a dish grid using `menu-item-card.tsx` (round photo, name, price, add)
> - `order-panel.tsx`, with lines, qty steppers, note, Payable amount, and the **Hold** and **Continue** buttons
> - `use-cart.ts`, `use-quote.ts`, `use-keyboard.ts`, and `checkout/` (empty shell for prompt 5)
>
> Restyle to match the Resto home reference. In the order panel, **remove the Dine In / Takeaway / Delivery / Aggregator tabs** and the guest/table line. The cart quotes with a default order type (Takeaway, or the last one used) until checkout.
>
> Keep these behaviours, each with a vitest:
>
> - F2 hold, F4 discount, F8 continue
> - held orders
> - offline cart storage (`src/lib/pos/cart-storage.ts`)
> - quotes via `previewBill`
>
> Fix the TS tax sum at `register.tsx:2932`: show the server's CGST, SGST and IGST rows, or have `preview_bill` return `tax_paise`. No behaviour change beyond the layout. Update `e2e/pos-register.spec.ts`.

### Prompt 3: Remove product variants (branch `feat/menu-single-price`)

> Make every menu item a single-price product. Keep `menu_item_variants` as a hidden storage row, because past bills reference it and financial rows are immutable.
>
> 1. Migration:
>    - Each item has exactly one active variant, named "Regular". Add a partial unique index on `(item_id) where active`.
>    - For items with more than one active variant, keep the lowest `sort_order`/oldest one and deactivate the rest (never delete). Print a NOTICE listing affected items.
>    - `save_menu_item` creates or updates that variant's price in the same transaction. Add `app.item_default_variant(item_id)`.
>    - `snapshot_lines`, price lists and channel prices stay unchanged.
> 2. Admin menu (`admin/menu/items-panel.tsx`, `page.tsx`, `src/lib/menu/schema.ts`, `csv.ts`):
>    - delete the Variants section
>    - keep one Price field, plus per-order-type overrides without a variant picker
>    - load the variant by item, not by name
>    - make CSV `variant_*` columns optional (default "Regular"), and accept `price_paise`
> 3. Remove the variant picker from:
>    - the POS (`chooseItem` always adds directly; add-ons still open a dialog)
>    - the captain desk
>    - customer QR `table-order.tsx`
>    - floor quick-add
> 4. Hide `variant_name` when it is "Regular" on: cart, KOT (`print-kot.tsx`), receipt (`print-bill.tsx`, `receipt-format.ts`), KDS, bulk bills, reports.
> 5. Tests:
>    - pgTAP: single active variant, the dedupe migration, save_menu_item
>    - vitest: menu schema and CSV
>    - Playwright: update the specs that assert "Regular" (`customer-table`, `captain-flow`)
>    - regenerate seed so `01_restaurants.sql` and `demo-ui.sql` stay consistent

### Prompt 4: AC and Non-AC rooms (branch `feat/floor-service-mode`)

> Add `floors.service_mode text not null default 'table' check (service_mode in ('table','counter'))`. Table mode is the AC room: tables, QR menu and reservations. Counter mode is Non-AC: no tables, no table names.
>
> - **SQL:**
>   - `save_floor` takes `p_service_mode`.
>   - Add `bills.floor_id uuid null`, indexed, with RLS unchanged.
>   - `place_order`/`place_register` take `p_floor_id`. Dine-in on a counter floor needs no table; dine-in on a table floor still requires one.
>   - Refuse table-only actions on counter floors: `customer_table` (blocks QR menu and ordering), `request_bill` and the `place_customer_order` re-lock (both bypass `customer_table`), `save_table`, `create_tables_bulk`, `reserve_table`, `update_reservation`, `open_table`, `move_table`, `split_bill`, `captain_send`.
>   - Refuse switching a floor to counter mode while it has active tables or open bills.
>   - pgTAP for each guard, plus tenant isolation.
> - **UI:**
>   - Floor dialog (`admin/floors/floor-manager.tsx`): add a mode selector "AC – table service" / "Non-AC – counter". Counter floors hide Add table, Bulk add and the QR column.
>   - Filter to table-mode floors in `src/lib/floor/load.ts`, `groupTablesByFloor` (`src/lib/floor/admin-schema.ts`), the refetches in `floor-map.tsx`, `tables-hub.tsx` and `captain-desk.tsx`, and `suggestTablesForParty`.
>   - Prints and KDS (`print-kot.tsx`, `print-bill.tsx`, `kds-helpers.ts`) show "Non-AC" instead of "No table" or a table name.
> - **Seed:** "AC Hall" (table mode, existing tables and QR) and "Non-AC Hall" (counter mode). Regenerate types.

### Prompt 5: AC room pricing (branch `feat/ac-price-list`)

> AC-room bills use their own item prices. Extend `price_lists` with `floor_id uuid null references floors`, and replace the unique constraint with uniqueness on `(restaurant_id, order_type, floor_id)`, nulls not distinct.
>
> - Price resolution order, in Postgres only (`resolved_price_paise`, `quote_menu_line`, `snapshot_lines`, `preview_bill`, `place_order` take an optional `p_floor_id`): floor list → order-type list → base price.
> - Drop and recreate overloaded functions carefully. Grants and the PostgREST reload must still work.
> - Admin menu: an "AC price" field per item, plus a bulk "AC = base + N%" action. The % maths happens in an RPC.
> - Receipt and reports show the room.
> - pgTAP covers AC versus Non-AC versus Takeaway totals, tax and round-off, plus bill numbering being unaffected.

### Prompt 6: Single checkout popup (branch `feat/pos-checkout-popup`)

> Replace the two-step checkout dialog with one large Astryx `Dialog` (about 960px, fits 1366×768 without scroll; full-screen on a tablet), matching the Resto Payments reference.
>
> - **Left, bill summary (server numbers only):** items, subtotal, discount, CGST/SGST(/IGST), round-off, total, room/table.
> - **Right:**
>   1. Order type: AC / Non-AC / Takeaway as a segmented control. AC shows a table picker of free tables in the AC floor. Changing it re-quotes through `previewBill` with the order type and floor.
>   2. Payable amount.
>   3. Method: **Cash / UPI / Card** only. Remove wallet and other from the POS.
>   4. Amount received field with an on-screen keypad and quick-cash chips.
>   5. **Remaining / Change** from the `payment_remainder` and `tender_result` RPCs, debounced.
>   6. A **Split payment** toggle shows exactly two rows (method + amount). The second amount is the server remainder, and the user can't add a third.
>   7. A **Complete payment** button (green; Enter submits).
> - **On Complete:** `placeRegister`, then `settleBill`, then **always** auto-print through `requestPrint` (`src/lib/pos/print-bridge.ts`). Then a small **"Order complete — New order"** popup showing bill number, total and change. Enter or N starts a new order and focuses search.
> - Remove the "Proceed to payment" step, the manual **Print bill** button in the POS and receipt dialog, and the Payment 1/Payment 2 UI. Reprint stays available only in Admin → Reports → Bills.
> - UPI pending or confirmation (`confirmUpiPayment`, manager PIN) stays inside the same popup.
> - Fix the `bill_by_counter` bug: settle all returned bills (`placed.bills`), or quote and settle per bill.
> - Tests:
>   - vitest: the popup state machine (cash exact, cash with change, UPI, card, split cash+UPI, split short, UPI pending)
>   - Playwright: an end-to-end counter sale for each method plus split, asserting auto-print was requested and the New order popup appears
>   - update `e2e/pos-guest.spec.ts` and `e2e/bill-print.spec.ts`

### Prompt 7: Customer while billing (branch `feat/checkout-customer`)

> At the top of the checkout popup's right column (the customer card in the Resto Payments reference), add a customer field.
>
> - Search by phone or name (`searchCustomers`). When there is no match, show inline **Add customer** with name and phone, using `createCustomer` → `find_or_create_customer` and its duplicate handling.
> - On attach, re-quote, because membership discounts are applied in `preview_bill`. For recalled open bills, use `attachOpenBillCustomer` before settle.
> - Show name, phone and loyalty points. Allow Remove.
> - Remove the separate Guest dialog's customer section from the order panel, but keep the order note.
> - Optional: a "Redeem points" chip that uses `quoteLoyaltyRedemption` and adds a `loyalty` tender. The server validates it. Do this only if it doesn't add a third visible tender row.
> - Tests: vitest for the customer field states; Playwright to add a new customer during checkout and see them on the receipt and in Admin → Customers.

### Prompt 8: Other pages from the reference (branch `feat/ui-resto-pages`)

> Restyle these to the matching Resto reference sections, using Astryx components and theme tokens only:
>
> - Admin → Customers list and detail (the Add Customers ref)
> - `/tables` floor view (Select Tables ref), AC floor only, with status as colour + icon + text
> - Held orders dialog (Hold Order ref)
> - the offline banner and queue (Offline Order ref, `src/app/offline/page.tsx` and the offline cart)
> - the admin dashboard, with the same cards and type scale
>
> No behaviour changes. Update `e2e/ui-screenshots.spec.ts` baselines and `docs/ui-audit.md`.

### Prompt 9: Hardening sweep (branch `chore/pos-redesign-hardening`)

> - Fix the remaining `react-hooks/set-state-in-effect` lint errors in the new register modules.
> - Run the full suite: lint, typecheck, vitest, pgTAP, Playwright on the hosted DB config, and `astryx doctor --built`.
> - Lighthouse accessibility on `/pos` and the checkout popup must be at least 98.
> - Test with the keyboard only: add item → Continue → choose Non-AC → cash with change → auto-print → New order.
> - Update `docs/ui-audit.md`.

## Critical files

- `src/app/(staff)/pos/register.tsx`, `src/lib/pos/actions.ts`, `src/lib/billing/{actions,schema}.ts`, `src/lib/pos/print-bridge.ts`
- `src/app/(staff)/admin/menu/items-panel.tsx`, `src/lib/menu/*`
- `src/app/(staff)/admin/floors/floor-manager.tsx`, `src/lib/floor/{load,admin-schema,reservations}.ts`, `src/app/(staff)/floor-map.tsx`, `tables/tables-hub.tsx`
- `src/themes/restaurant.ts`, `src/app/(staff)/staff-shell.tsx`
- SQL: `snapshot_lines` / `place_order` / `preview_bill` / `settle_bill` (in `billing_core`, `captain_service`, `payment_channels`), `customer_table` and `reserve_table` (`floor_and_table_management`)

## Verification

- Each prompt ends green on: lint, typecheck, vitest, the pgTAP files touched, its Playwright specs, and `astryx doctor --built`.
- Final manual run at 1366×768 and 10-inch tablet sizes, for each case:
  - Non-AC cash sale with change
  - AC table sale at AC prices
  - takeaway split Cash+UPI
  - new customer added in the popup
  - receipt auto-prints showing "Non-AC" with no table name
  - customer QR for an AC table works; a Non-AC token is refused
