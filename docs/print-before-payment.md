# The bill prints before payment

The guest sees the bill first, then pays. Checkout has two steps, both on Enter:

1. **Print bill.** The order is saved (the bill number is given here), the bill prints with **Amount due** and no payment, received or change lines, and the kitchen slips go out.
2. **Complete payment.** The payment is taken and the bill is settled. Nothing prints again. **Reprint (R)** on "Order complete" prints the paid bill, with the payment lines.

The same steps apply to a new order, an order tab, a table bill (Tables > Settle in POS, or a bill request), and an unpaid bill opened again. An order that becomes one bill per counter prints every counter bill; one payment method settles them all, each for its own total. A UPI payment that still waits for confirmation keeps the bill open, and nothing prints when it is confirmed.

**Back** after printing keeps the bill in the order tab, unpaid. **More bill actions > Unpaid bills** lists every unpaid bill, so a takeaway bill is found again after a restart.

## What the server records

| Column on `bills`     | Meaning                                                |
| --------------------- | ------------------------------------------------------ |
| `printed_total_paise` | The total on the last bill printed before payment      |
| `printed_at`          | When                                                   |
| `changed_after_print` | The total changed after a print. It is never set back. |

| Row in `bill_events`    | When                                                           |
| ----------------------- | -------------------------------------------------------------- |
| `bill_printed`          | Every print and reprint, with who and the total on that paper  |
| `bill_print_failed`     | The printer refused it ("printed: no")                         |
| `changed_after_print`   | The total of a printed, unpaid bill changed: from, to, and who |
| `print_change_approved` | Paid after such a change: who took the payment, and why        |

`app.record_bill_print(bill, total on the paper, printed)` writes the first two. A trigger on `bills` writes the third, whichever screen made the change. `app.bill_print_state(bills)` tells the till what is still needed and adds up the total of several bills. The till decides nothing about money.

## When the total changes after a print

`app.settle_bill` refuses the old paper ("The bill changed after it was printed. Print it again.") and then asks why it changed. Printing again does not remove the question. The trick it watches for is printing a full bill, taking the cash, and removing items before settling.

The rule covers every change of the total, also an honest one such as a guest ordering one more coffee after the bill. The cashier picks a reason and goes on.

Nobody is asked to approve it, so this does not stop a dishonest cashier by itself. Read Reports > **Exceptions** > Changed after print: it counts these for each person, with how much less was paid than on the highest print.

## When the printer fails

The till shows why, logs "printed: no", and goes on to the payment. The banner stays until a print works. A printer never stops a sale. A failed second print does not remove the need for a reason.

## Installing it

`db/migrations/20261209110000_print_before_payment.sql` must be in the database **before** this version of the app is used; without it, step 1 cannot finish. It adds columns and functions and removes nothing. Tills that are not updated yet keep working: they never record a print, so they are never asked for a new one.
