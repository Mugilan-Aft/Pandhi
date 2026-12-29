# Kitchen printing

One billing PC, two printers. Bills go to the **bill printer**. KOTs go to the **kitchen printer**, which is on WiFi. Spooling is the native helper described in [desktop-printing.md](desktop-printing.md).

## What prints where

| Order                       | Kitchen printer                                                                                                | Bill printer                           |
| --------------------------- | -------------------------------------------------------------------------------------------------------------- | -------------------------------------- |
| Takeaway                    | KOT when the order is placed                                                                                   | Bill only                              |
| AC room (counter)           | KOT when the order is placed                                                                                   | Bill only                              |
| AC room (QR)                | KOT when the order arrives or is accepted                                                                      | Bill only                              |
| Non-AC (counter)            | KOT when the order is placed                                                                                   | Bill only                              |
| Non-AC (QR)                 | KOT when the order arrives or is accepted                                                                      | Bill only                              |
| Items added later           | A KOT with only the new items                                                                                  | Nothing                                |
| Bill voided                 | "CANCELLED", if its KOT had printed                                                                            | Nothing                                |
| Bill revised before payment | "ADDED" with new or extra items, "CANCELLED" with removed or fewer ones, both "REVISED (Rev n)" with the token | The bill again, "REVISED BILL (Rev n)" |

A bill that replaces an edited one (`replaces_bill_id`) never prints its whole order again. After an edit before payment ([bill-edit-before-payment.md](bill-edit-before-payment.md)), only its "ADDED" and "CANCELLED" tickets print, and the old bill gets no "CANCELLED" for all of it. A settled bill's edit prints nothing. Delivery and aggregator orders print none, as before. The "Print KOT" switch in Settings turns all of it off.

No order is taken by hand, so every dine-in order prints a KOT, AC and Non-AC, with or without a table. A KOT names the table (`Table NA-4 (Non-AC)`). Without a table it names the room or `Takeaway` and prints the bill's token number large, so the food can be matched to the guest.

Up to version 0.4.0, Non-AC orders printed no KOT and were never marked printed. `kotNonAcSince` in `printer.json` is the moment this PC first ran a newer version: older Non-AC tickets never print.

## One queue, in the till's server

`src/lib/pos/kot-queue.ts` runs inside the till's local server. Every staff page asks it to run: at once when the kitchen change signal moves, and every 10 seconds. Because there is one queue, two windows or a double click cannot print a ticket twice.

For each new ticket it:

1. Checks that the kitchen printer answers on its own IP address and port, within 2 seconds. The address comes from the printer's Windows TCP/IP port. Windows accepts jobs for a printer that is switched off, so "sent" alone proves nothing.
2. Notes in a small journal that the ticket is being sent, prints it, then notes it as printed.
3. Marks it printed in the database (`mark_kot_printed`).

| What goes wrong                           | What happens                                                                          |
| ----------------------------------------- | ------------------------------------------------------------------------------------- |
| Printer off or out of WiFi                | Nothing is spooled. The till says so and tries again every 10 seconds.                |
| App stops between sending and noting it   | The ticket prints again, headed **REPRINT**. A duplicate is better than a lost order. |
| Printed, but the database was unreachable | Not printed again. Only the marking is retried.                                       |
| Kitchen printer was uninstalled           | A clear error. A KOT never falls back to another printer by itself.                   |
| No kitchen printer was ever chosen        | Nothing prints by itself. The till asks: see below.                                   |

After 60 seconds the billing screen lists the waiting KOTs, with **Try again** and **Print on bill printer**. A KOT problem never stops an order or a payment, and a bill never waits for the kitchen printer.

## Old tickets

When this was built, about 110 takeaway and AC tickets in the database had never been marked printed. The till therefore remembers when kitchen printing was first used (`kotSince` in `printer.json`) and never prints a ticket older than that, or older than 12 hours.

## Files on the PC

In `%APPDATA%\com.annamithra.pos\`:

- `printer.json`: `billPrinter`, `kotPrinter`, `kotOnBillPrinter`, `kotCols`, `kotSince`, `kotNonAcSince`.
- `kot-journal.json`: tickets printed or being sent in the last 24 hours.

## No kitchen printer chosen

A KOT never goes to the bill printer silently. Until a choice is made, KOTs wait, and as soon as one is waiting every staff page says so and asks:

- **Print on bill printer** prints what is waiting now, this once. The next KOT asks again.
- **Choose kitchen printer** (owner) opens Settings. There the owner picks the kitchen printer, or **Bill printer, at the counter** if that is really wanted. That choice is saved as `kotOnBillPrinter` and the till stops asking.

Versions up to 0.3.2 used the bill printer without asking. After the update, a till with no kitchen printer chosen asks at its first KOT.

## Setting up the WiFi printer

1. Connect the printer to the **same router** as the billing PC, using the printer maker's tool. Print its network status page and note its IP address.
2. In the router, **reserve that IP address** for the printer. Otherwise it can change after a restart.
3. On the PC: Windows Settings > Printers & scanners > Add device > Add manually > **Add a printer using an IP address or hostname**. Choose device type **TCP/IP Device**, enter the IP address, then pick the printer's own driver. Name it "Kitchen". Do not add it as a "WSD" device: the till cannot check that kind of port.
4. In Annamithra POS: Settings > Restaurant > Printer. Choose it under **Kitchen printer**, press **Save kitchen printer**, then **Test kitchen printer**.
5. Place a takeaway order. The KOT must come out in the kitchen and the bill at the counter.
6. Switch the kitchen printer off, place another order, and take payment. The bill must print as usual and the till must report the kitchen printer. Switch it on: the KOT prints once.

**When KOTs stop:** check that the printer is on and connected, that the PC is on the same router and not on a phone hotspot, and that the printer's IP address has not changed.

## The kitchen display was removed

The kitchen works from paper, so the `/kds` screen is gone. `/kds` opens the user's home page. The `kitchen` role is no longer offered when adding a person. People who already have it keep it: they can sign in, they land on Attendance, and they can clock in and out. Nothing was changed in the database. Their role can be changed, or they can be deleted, on the Team screen. Tables, stations, tickets, stock and all history are unchanged.

Nothing marks a kitchen item "preparing", "ready" or "served" any more, so `kot_items.status` stays `new`. What read it:

| Reader                                          | Effect                                           | Handling                                                                           |
| ----------------------------------------------- | ------------------------------------------------ | ---------------------------------------------------------------------------------- |
| `capture_kot_line`, `release_held_lines`        | New items join a ticket that is not served       | They also need `printed_at` to be empty, so a printed ticket never takes new items |
| `dashboard_board`, "On Progress"                | Counted paid bills with unserved items, for ever | `loadDashboardBoard` counts open bills instead                                     |
| `dashboard_board`, "Performance"                | Kitchen speed, from served times                 | Card removed                                                                       |
| "KOT ready" notices                             | Sent by the kitchen display                      | Filter removed; old notices stay under All                                         |
| `customer_order_view` (QR menu)                 | Guest saw Preparing and Served                   | Guest sees Placed, then Paid                                                       |
| `kot_board`, `bump_kot_item`, `recall_last_kot` | Used only by the display                         | Left in the database, unused                                                       |

`restaurants.kds_show_counter_orders` is deprecated and left in place.
