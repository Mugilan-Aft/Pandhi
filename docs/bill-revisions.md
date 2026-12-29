# Bill revisions: edit a printed bill before payment, same number

A bill that is printed but not paid can be revised as often as needed. The **bill number and the token stay the same**; each revision gets a number (Rev 2, Rev 3, …). Once a payment is taken, the bill can no longer be revised; settled bills keep the void and return rules.

This replaces the void-and-reissue edit of [bill-edit-before-payment.md](bill-edit-before-payment.md) for open, unpaid bills. That function (`app.edit_open_bill`) stays in the database for requests made before this change, but the till no longer calls it.

> **GST note for the owner.** Revising an issued bill under the same number means two printed slips can carry the same number with different totals. The till marks every reprint **REVISED BILL (Rev n)**, with "Replaces all earlier prints of this bill", and keeps every revision. Please confirm with your CA that revising a bill under the same number before payment is acceptable for your GST invoicing. If it is not, the earlier void-and-reissue edit (new number each time) is the alternative.

## Why it is guarded

A guest may still hold an earlier slip with the same number and a higher total: the "print high, settle low" fraud. So:

- Every revision is kept in `bill_revisions`, append-only, with the full lines and totals, who made it, who approved it, the reason, and the highest total printed so far.
- A cashier's revision that **lowers** the total after a print, or removes or reduces an item, waits for an owner or manager to approve it from their own sign-in (Notifications). There is no PIN (batch 3).
- The owner can require approval for **every** revision after a print: Settings > Restaurant > **Bill revisions**. Off by default.
- Bills revised more than 3 times (owner setting) are flagged in Reports > **Revised bills**.

| Change after the bill was printed     | Owner, manager | Cashier                        |
| ------------------------------------- | -------------- | ------------------------------ |
| Add items, raise a quantity           | Saved at once  | Saved at once                  |
| Remove or reduce an item, lower total | Saved at once  | Waits for a manager's approval |
| Any change, with "every revision" on  | Saved at once  | Waits for a manager's approval |
| Before the first print                | Saved at once  | Saved at once                  |

Every revision needs a reason (pick list, or "Other" with words).

## The database

Migration `20261213100000_bill_revisions.sql`, additive:

- `bills.revision_no` (1 for every bill so far) and `bills.revised_at`.
- `bill_revisions`: one row per revision. Revision 1, the bill as it was first printed, is written at the first revision. An update or delete is refused by a trigger; staff may only read their own restaurant's rows.
- `restaurants.revise_needs_approval` (false) and `restaurants.revision_flag_after` (3), saved with `app.save_revision_settings` (owner).
- `app.revise_open_bill(bill, expected revision, lines, discounts, notes, order note, reason code, reason)`:
  1. Locks the bill. Refused if it is not open, has any payment, or its revision is not the one the till showed: "This bill was changed on another device, reload it".
  2. Prices the new lines with the same functions as a new order (`snapshot_lines`, `compose_bill`), in the bill's own room and order type. The till sends only items, quantities and notes.
  3. If a cashier's change needs approval, nothing is changed: a request is stored and the answer is "waiting for a manager". The approval (`approve_bill_action`) applies it, provided the bill is still at that revision.
  4. Otherwise the lines are changed in place (lines that stay keep their id), the totals are recomputed, `revision_no` goes up and the revision is stored.
- `app.settle_bill` takes `p_expected_revision`. A payment against a revision that is no longer current is refused: "The bill was edited, review the new total". Tills older than 0.5.2 do not send it; for them the existing print check still applies.

### Stock

Both restaurants deduct stock **at payment** (`stock_deduct_on = 'settle'`), so an open bill has moved no stock: payment posts the final lines once. With deduction **when the order is sent** (`'kot'`, not offered on screen), a revision posts only the difference per inventory item, linked to the bill, and a later void returns it as well.

### Kitchen

The kitchen never gets the same item twice. A revision compares the bill with what the kitchen has **printed** for it:

- new or more of an item: an **ADDED** ticket;
- removed or fewer: a **CANCELLED** ticket;
- both carry the same bill number and token and **REVISED (Rev n)**.

Tickets not printed yet are replaced. A ticket keeps what it said when it was sent (`kot_items` now stores the item, size, note and quantity), so a line that is changed or removed later does not change an old ticket.

## The till

- Settle: **Edit items**, while the bill is open and unpaid. It says **Rev n** once revised.
- The bill's items go into the cart with the banner "Editing bill X (revision n). Bill number and token stay the same." and a reason.
- **Save and print** revises the bill, prints it again on the bill printer with **REVISED BILL (Rev n)** and "Replaces all earlier prints of this bill", and reopens Settle with the new total. **Ask a manager** when approval is needed. **Cancel** leaves the bill as it was.
- Unpaid bills shows the revision number. A failed print never stops a revision or a payment.

## Reports

- Reports > **Revised bills**: revisions, first and last total, the change, who revised, and a flag above the limit.
- The audit log has a `revised` event for every revision with the reason, the approver, the item changes and both totals.
