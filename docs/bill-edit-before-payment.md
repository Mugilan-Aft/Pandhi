# Edit bill items before payment (replaced)

> **Replaced by [bill-revisions.md](bill-revisions.md).** The till now revises an open, unpaid bill under the same number and token. This void-and-reissue design is kept below for the record; `app.edit_open_bill` stays in the database for requests made before the change.

A printed bill that is not paid yet can be corrected from the Settle dialog. The printed bill is never changed: it is voided, a new bill with a new number is issued with the corrected items, printed, and paid. The voided number stays in the series.

## Where the code differs from the request

| The request assumed                                                                     | The code                                                                                                                                                                                      | What this does                                                                                                                                   |
| --------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ |
| Reuse `app.perform_bill_action('edit')`                                                 | It voids the bill and copies the **same** lines to a new open bill. Nothing can change lines on an open bill afterwards: there is only `add_items`.                                           | A new function, `app.edit_open_bill`, voids and issues in one transaction with the **new** lines, priced in Postgres like a new order.           |
| Respect `approval_policy.bill_edit` and the manager PIN (`src/lib/approvals/policy.ts`) | Removed in batch 3 (prompt 6): there is no PIN, and the approval switches are gone. The column stays, unused.                                                                                 | The role rules of `docs/approvals.md`: an owner or manager edits with a reason; a cashier sends the edit as a request, which a manager approves. |
| A reissued bill would send a full new KOT                                               | Its tickets are created, but the KOT queue never prints tickets of a replacement bill (`printsInKitchen`). The kitchen also got a whole-ticket CANCELLED for the old bill when it was voided. | Tickets now carry a kind. An edit creates only `added` tickets (new or increased items) and `cancel` tickets (removed or decreased); see below.  |
| Link old to new; add the column if missing                                              | `bills.replaces_bill_id` (new to old) exists, and the bill events carry `linked_bill_id` and `linked_bill_no`.                                                                                | No new column for the link.                                                                                                                      |

## The database

Migration `20261212100000_edit_before_payment.sql`, additive only:

- `kots.kind` (`order`, `added`, `cancel`; default `order`) and `kot_items.qty` (null means the whole line).
- `bill_action_requests.proposed` (jsonb): the edited lines, discounts and notes of a cashier's request.
- `app.edit_open_bill(bill, lines, discounts, notes, order note, reason code, reason)`: owner or manager. Refused if the bill is not open or has any payment.
  1. Voids the old bill (`voided` event with the reason, old and new number and both totals) and reverses its stock once.
  2. Issues the new bill: same table, room, order type, customer and terminal; lines priced by `snapshot_lines` and `compose_bill`; `replaces_bill_id` set. Its lines post their stock once (the existing KOT trigger), but create no ordinary tickets.
  3. Kitchen difference against what the kitchen already **printed** for the old bill, per item, size, add-ons and note: an `added` ticket for each new or increased quantity, a `cancel` ticket for each removed or decreased one.
  4. A `reissued` event on the old bill and a notice to the owners and managers.
- `app.request_bill_action` takes an optional `p_proposed`. `app.approve_bill_action` runs `edit_open_bill` with it.
- The settled-bill edit (`perform_bill_action('edit')`) creates no tickets any more: that food was served.

Old tickets of a voided bill that was edited never print CANCELLED for the whole ticket: only the `cancel` ticket speaks for it.

## The till

- Settle dialog: **Edit items**, hidden when any payment exists (also a pending UPI).
- Edit items closes the dialog and loads the bill's lines, discounts, customer, order type and table into the cart, with the banner "Editing bill X. The old bill will be voided and a new bill issued." and a reason (pick list plus "Other").
- **Save changes** (owner, manager): the new bill prints on the bill printer and Settle opens for it. **Ask a manager** (cashier): the request waits in Notifications; after approval the new bill is in Unpaid bills.
- **Cancel** goes back to Settle with the original bill untouched.

## Tests

pgTAP `db/tests/edit_before_payment.sql`: edit an open printed bill, refused after a payment, RLS across tenants, stock, the KOT difference. Vitest for the edit state. Playwright: print, edit, print again, pay.

## Known gaps

- Deleting a bill that was edited earlier: the kitchen's "CANCELLED" slip lists only the items its own tickets had (what the edit added), not what it carried over from the bill it replaced.
- A cashier's request shows the manager the reason, not the changed items. The manager sees them in the new bill after approving.
- The till's own server code changes, so the tills need a new installer (0.5.1) before Edit items appears there.
