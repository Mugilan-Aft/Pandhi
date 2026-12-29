# Who may do what

There is no PIN. Who may do something is decided by who is signed in. Every one of these needs a reason and is in the audit log with the person's name. Postgres enforces all of it; the screens only show it.

| Action                            | Owner, manager    | Cashier                                            |
| --------------------------------- | ----------------- | -------------------------------------------------- |
| Discount marked "Needs a manager" | Applies at once   | Asks, or picks a normal discount                   |
| Edit, delete or return a bill     | Reason, then done | Asks for an edit or a return. Cannot delete.       |
| Cash or UPI refund                | Reason, then done | Not allowed                                        |
| UPI without a UTR                 | Reason, then done | Reason, then done                                  |
| Wastage above the limit           | Recorded at once  | Waits for approval (the inventory role too)        |
| Bill changed after it was printed | New print, reason | New print, reason ([why](print-before-payment.md)) |

Owners and managers answer requests from their own sign-in: the bell, **Waiting for approval**. Wastage is answered under Inventory, Wastage.

## Discounts

Menu, Discount, **Needs a manager** marks a discount.

1. The cashier chooses it at checkout, writes why, and presses **Ask a manager**. The order stays in its tab, so the next guest can be served.
2. The owners and managers get a notice with the cashier, the amount of the order and the reason. They approve or decline.
3. At checkout the cashier sees "approved" and presses **Add**.

A request ends after 2 hours. An approval is for one order and ends after 1 hour. Items can be added to that bill later, and the bill can be split, without asking again. The rule sits on the bill itself (`app.check_bill_discounts`), so no way of placing an order goes around it.

An approval belongs to the cashier and the discount, not to exact items. A cashier could use it for another order of their own. The bill shows which approval was used, and Exceptions counts every discount.

## Attendance

On the shared PC a person clicks their card and confirms. The network and location checks are unchanged. `attendance_entries.recorded_by` and `clock_out_recorded_by` keep who was signed in. The month file lists, under `recordedBy`, other people who clocked somebody in or out.

Anybody at a signed-in PC can clock in a colleague. Watch `recordedBy`: on one shared PC it is normal that it names the cashier of the shift.

## Exceptions

Reports, **Exceptions** counts for each person what nobody had to approve: discounts, edits, deletes, returns, refunds, wastage, UPI without a UTR, and bills **changed after print**. For the last one the amount is how much less was paid than on the highest print.

## What is left of the PIN, and why

- `staff.pin_hash` and `restaurants.approval_policy` stay in the database. Nothing in version 0.5.0 reads them.
- Database functions keep their PIN parameter, and ignore it, for tills on 0.4.0. So do `match_cashier_pin`, `confirm_own_pin`, `approve_discount` and `set_staff_pin`, which only 0.4.0 calls and which still check the PIN.
- `db/later/20261220100000_take_away_pin_functions.sql` closes those four. Apply it when every till runs 0.5.0 or later.
- A 0.4.0 till cannot say why a bill changed after print. The log then says "Old till version".
