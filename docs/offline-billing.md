# Billing without internet

Status: **parked.** The choices, effort and plan are weighed in [offline-billing-design.md](offline-billing-design.md); this file has the trial results and the details. None of it is in the app. The till opens offline today ([desktop-offline.md](desktop-offline.md)), but Continue and Pay stay disabled until Neon answers.

## Recommendation

Run an embedded Postgres (PGlite) inside the till's local server. It runs the same SQL functions as Neon, so no money rule is written twice. Every offline sale is written to a flushed journal file before it prints, and Neon applies each one exactly once.

Two things must be decided first: the bill number series, and the length of today's bill numbers.

## What the trial showed

PGlite 0.6.2 under Node, with every file in `db/migrations`, the test seed and the pgTAP tests, on the development PC, 8 Dec 2026.

| Question                 | Result                                                                                                                                                    |
| ------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Do our migrations run?   | All 63, unchanged. Stand-ins were needed for what Neon provides: roles, `auth.uid()`, `neon_auth`, and the old Supabase `auth.users` and `storage` tables |
| Do the tests pass?       | 16 of 19 files pass, 317 checks. See below for the other three                                                                                            |
| Same totals as Neon?     | 200 random carts with discounts on a Neon test branch and locally: 180 identical in every field, 20 refused with the same message, 0 different            |
| Start-up                 | 1.0 to 1.6 s to open an existing database, up to 3.2 s after a crash. About 16 s to build one from nothing                                                |
| Size                     | 27 MB package, 65 MB empty database, about 350 MB of memory for the test process                                                                          |
| App killed during a sale | 12 forced kills, 16 confirmed sales, none lost, no duplicate numbers. Most kills landed before the first sale finished, so stage B needs a longer run     |
| Power cut during a sale  | **Not safe by itself.** PGlite runs with `fsync` off, so Windows may still hold the last writes in memory                                                 |

The three files that did not pass:

- `billing_numbers` opens several connections at once with `dblink`, which PGlite does not have. PGlite has one connection, so two local sales cannot overlap.
- `table_service` and `tenant_isolation` stopped on permissions. The trial's stand-in roles do not have Neon's exact grants. Stage B must build the local database from a schema dump of Neon and pass both.

PGlite is Postgres 19 and Neon is Postgres 18. Nothing differed in the trial. Pin the PGlite version, and run the 200-cart comparison in every release.

The alternative is a full Postgres for Windows beside the app. It flushes to disk properly and matches Neon's version, but it adds a background service, a port and upgrades of its data folder to every till. It was not tried. The journal below removes the reason to want it.

## Surviving a power cut

The journal is the record. The local database can be rebuilt from it.

1. The local Postgres prices the order, gives it a number and settles it.
2. The complete sale is added to a journal file, encrypted with the till's key, and flushed to disk with `fsync`.
3. Only then does the bill print and the screen say it is paid.
4. On start, sales in the journal that are missing from the local database are put back. A database that will not open is rebuilt from the last copy of the menu and the journal.

A power cut before step 2 finishes leaves no paper and no sale. After it, the sale is safe. The journal is also copied to the backup folder, and a sale leaves it only when Neon has confirmed it.

## Bill numbers

### Today's numbers are one character too long

GST rule 46 allows at most 16 characters. Live numbers look like `TC/2026-27/000064`, which is 17. This is already true of every bill, online ones included, and is separate from working offline. Ask the accountant. Old bills are not renumbered.

### Why one series cannot be shared

While the till is offline, QR and captain orders still open bills in Neon from the same counter. Both sides would give out the same next number. The `terminal` setting does not help: `allocate_bill_no` keeps a counter per terminal but leaves the terminal out of the number, so the second bill breaks `bills_bill_no_unique`.

### Proposal

GST allows several series. The till gets its own, used only while offline:

| Series                                     | Example             | Length | Given out by |
| ------------------------------------------ | ------------------- | ------ | ------------ |
| Neon, as today                             | `TC/2026-27/000065` | 17     | Neon         |
| Neon, if the accountant wants it shortened | `TC/26-27/000065`   | 15     | Neon         |
| Offline till                               | `TCA/26-27/00001`   | 15     | The till     |

- Only the till gives out `TCA` numbers, so they run 1, 2, 3 with no gaps and no clash. Neon stores the number that was printed and never changes it.
- Neon registers the series for one installation, while online. A replaced or reinstalled PC gets `TCB`, so a lost disk can never lead to a number being used twice.
- A new financial year starts again at 1, as now.
- If a PC is destroyed with unsent bills, their numbers are a gap that the owner must explain. Printed bills and the backup folder are the evidence.

## Sending sales to Neon

Sales go in order, one at a time, each with a UUID made on the till.

A new function, `app.import_till_sale(p_op uuid, p_sale jsonb)`, does all of this in one transaction: checks the caller and the series, stores the bill, its lines and payments, creates its tickets as already printed, posts stock, and saves the UUID with its result in a new table, `till_ops`. If the UUID is already there, it returns the saved result and changes nothing.

| Case                                        | What happens                                                                                                                     |
| ------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| Neon saved the sale but the reply was lost  | The till sends it again and gets the saved result. One bill                                                                      |
| A price changed in Neon meanwhile           | The printed price stands. Neon recalculates tax and totals from the prices on the bill, and a mismatch goes to "Needs attention" |
| Stock goes below zero                       | The sale stands, because the food was served. Stock goes negative and shows in the low-stock list                                |
| Shift close                                 | Not possible offline, or while sales are unsent. The sale is counted in the shift that was open on the till                      |
| A phone changed an order meanwhile          | The till only makes new, fully paid bills offline. It never changes a bill that Neon already has, so there is nothing to merge   |
| The table was given to other guests in Neon | The imported bill is already paid. It keeps the table's name and does not occupy the table                                       |
| The PC clock is wrong                       | The till already refuses to work offline if its clock moved back. Neon rejects times in the future                               |
| A staff member was made inactive meanwhile  | The sale is kept, with that person's name, and is marked for the owner                                                           |
| Neon rejects a sale for any reason          | It stays in the journal and in "Needs attention". Later sales continue. Nothing is dropped                                       |

## What works offline

| Works                                                        | Waits for the internet                         |
| ------------------------------------------------------------ | ---------------------------------------------- |
| Takeaway, Non-AC, and new AC table bills paid at once        | Bills already open in Neon, and adding to them |
| Cash. UPI and card recorded as "taken, not verified"         | Razorpay, WhatsApp, loyalty points             |
| Bill and KOT on their own printers, by the same rules as now | QR orders, captain phones                      |
| The usual discounts                                          | Discounts that need a manager, voids, refunds  |
|                                                              | Menu changes, reports, shift close             |

The number of unsent bills is always on screen. Sign-out and shift close warn while there are any, and the uninstaller refuses.

## Changes this needs

- A migration: `till_series`, `till_ops` and `app.import_till_sale`, with RLS and pgTAP tests. It only adds things.
- In `AGENTS.md`, after the money rule: "The desktop till may run the same Postgres functions in its embedded database while offline. Neon recalculates every imported sale. TypeScript still never computes money."

## Questions for the accountant

1. Our bill numbers have 17 characters and rule 46 allows 16. Should we shorten them now, or from 1 April? Does anything need doing for bills already issued?
2. May we use a second series, such as `TCA/26-27/00001`, only for bills made while the internet is down?
3. Must the second series be declared in the "documents issued" table of GSTR-1 (table 13)?
4. If a PC is lost with unsent bills, is a written note enough for the missing numbers?
5. Is it acceptable that a bill reaches our records hours after it was printed, with its original date and time?

## Decisions for the owner

1. Approve the separate offline series, after the accountant agrees.
2. Accept UPI and card offline as "taken, not verified". The till cannot check that the money arrived.
3. Approve the migration on the production database.

## Stage B, after approval

1. The migration and its tests, on a Neon test branch.
2. The local database, built from a schema dump, and the copy of the menu.
3. The journal, then offline sales behind a setting that is off by default.
4. Sending, "Needs attention", and the unsent count.
5. Tests: 200 carts on both databases; the network cut at each step of a sale; the app killed during a sale and during sending; the PC powered off during sales; the same sale sent twice; QR orders placed while the till is offline.
6. One day's trial on one till before release.
