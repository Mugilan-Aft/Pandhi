# Offline billing: design review

Status: **design only.** No offline billing is in the app. Without internet the till opens and shows the menu, and Continue and Pay stay off ([desktop-offline.md](desktop-offline.md)).

This document weighs the choices and gives a plan. The trial results behind it, and the questions for the accountant, are in [offline-billing.md](offline-billing.md).

## Recommendation

1. **Do not write a second tax engine.** Run the same Postgres functions in a small Postgres inside the till.
2. **Start with cash only.**
3. **Give the till its own bill number series**, after the accountant agrees.
4. **Try a second internet line first.** A 4G router or a phone hotspot costs far less than any of this and covers most outages. Build offline billing only if bills are still lost after that.

## The options

### (a) A shared tax and total engine

A TypeScript engine for the till, checked against golden vectors made by pgTAP, versus the real functions in an embedded Postgres (PGlite).

|                          | TypeScript engine + golden vectors                                          | Same SQL in the till                               |
| ------------------------ | --------------------------------------------------------------------------- | -------------------------------------------------- |
| `AGENTS.md` money rule   | Breaks it: money logic exists twice                                         | Keeps it; one sentence must allow the second place |
| Size of what is copied   | Variants, add-ons, room prices, discounts and caps, tax, service, round-off | Nothing                                            |
| How errors show up       | Only where a vector exists. A rule changed in SQL alone is wrong offline    | A different Postgres version could behave apart    |
| Evidence so far          | None                                                                        | 200 random carts on both: 0 different results      |
| Cost on the PC           | Nothing                                                                     | 27 MB package, 1 to 3 s at start, more memory      |
| Work for every later fix | Twice, for ever                                                             | Once                                               |

**Choice: the same SQL.** Golden vectors are still worth having: the 200-cart comparison must run in every release, because the till's Postgres is version 19 and Neon is 18.

### (b) A durable queue of sale intents, with idempotency keys

A sale is written down on the till before the paper prints, and sent later.

- Each sale gets a UUID on the till. Neon stores the UUID with its result. The same UUID again returns that result and changes nothing, so a lost reply never makes two bills.
- The queue holds the **finished sale** (lines, prices, tax, total, number, payment), not only the wish to sell. The guest has paper in hand, so the sale cannot be priced again later at other prices.
- The record is an encrypted file that is flushed to disk (`fsync`) before printing. The embedded database is not the record: it runs without `fsync`, and a power cut can lose its last writes.
- A sale leaves the queue only when Neon confirms it. Sign-out, shift close and uninstalling warn while any are unsent.

**Choice: yes, as above.** IndexedDB is not suitable: the browser may clear it, and it is not encrypted.

### (c) Bill numbers

GST rule 46 asks for a consecutive serial number of at most 16 characters, unique for the financial year, in one or several series. This is our reading; **the accountant decides.**

|                        | Ranges reserved from today's series                                  | A separate series for the till                     |
| ---------------------- | -------------------------------------------------------------------- | -------------------------------------------------- |
| Example                | The till holds 000501 to 000600 for later                            | `TCA/26-27/00001`                                  |
| Gaps                   | Every unused number. Each must be explained or reported as cancelled | None while the PC lives                            |
| Order by date          | Broken: 000501 may be issued days after 000700                       | Kept inside the series                             |
| Two sides, same number | Possible if a PC is restored from a backup                           | Not possible: a new installation gets a new letter |
| Long outage            | The range can run out                                                | Never runs out                                     |
| Filing                 | One series with holes                                                | One more line in GSTR-1 table 13                   |

**Choice: a separate series**, used only while offline. Today's numbers (`TC/2026-27/000064`) have 17 characters. That is a separate question for the accountant and is true of online bills too.

### (d) An import function that recalculates

`app.import_till_sale(p_op, p_sale)` on Neon, one transaction for each sale:

1. Check the caller, the restaurant, the series, the number and the time.
2. Calculate the bill again from the prices printed on it.
3. **Equal:** store it as a settled bill, exactly as printed, with its payment, tickets and stock.
4. **Not equal:** store it as "held" and show it to the owner under Needs attention. The owner accepts the printed bill or records why not. It is never changed silently and never dropped.

Recalculating finds bugs and edited files. It does not prove that the prices were right: a price that was changed on the PC would recalculate correctly. So the import also compares each price with the menu of that time and marks differences for the owner.

### (e) Conflicts and stock

The rule that removes most conflicts: **offline, the till makes only new bills that are paid at once. It never changes a bill that Neon already has.**

| Situation                           | Result                                                                             |
| ----------------------------------- | ---------------------------------------------------------------------------------- |
| Item sold out in Neon meanwhile     | The sale stands, the food was served. Stock goes below zero and is listed          |
| Price or discount changed meanwhile | The printed price stands, with a note for the owner                                |
| Table given to other guests         | The imported bill is already paid and does not occupy the table                    |
| Shift                               | Counted in the shift that was open on the till. No shift close with unsent sales   |
| Staff member switched off meanwhile | The sale is kept and marked                                                        |
| PC clock wrong                      | The till refuses to sell if its clock moved back. Neon refuses times in the future |
| Two tills offline                   | Each has its own series and its own queue, so nothing to merge                     |
| Bill changed after it was printed   | Not possible offline: a printed bill can only be paid, or voided online later      |

The bill now prints before payment ([print-before-payment.md](print-before-payment.md)). Offline the order is: calculate, write to the queue as "printed, not paid", print, take cash, write "paid". A bill that was printed and never paid must also reach Neon, as an unpaid bill that a manager voids. Otherwise its number is a gap. **This step is new and not in the trial.**

### (f) Cash only

**Choice: yes, for the first version.** Cash is the only payment the till can check by itself: the cashier holds it. It needs no "taken, not verified" state, no matching with a bank statement, and the shift's expected cash already covers it. UPI guests still pay during an outage if their phone has data, so (g) may be needed soon after.

### (g) UPI and card without internet

| Method                   | Can the guest pay?                  | Can the till know?                                              |
| ------------------------ | ----------------------------------- | --------------------------------------------------------------- |
| UPI, printed or shown QR | Yes, with the guest's own data      | Only from the soundbox or the merchant app on a phone with data |
| Card machine             | Yes, if the machine has its own SIM | Only from its slip                                              |
| Razorpay and other links | No, they need our server            | No                                                              |

Version 1: the till says "cash only while offline". Version 2, if the owner wants it: record UPI or card as **taken, not verified**, with the last 4 digits of the UTR or the slip number required, shown separately in the shift report, and confirmed by a manager after the import. A screenshot on the guest's phone is never proof.

## Effort

One developer, working days. Estimates, not promises.

| Part                                                                   | Days              | State                                        |
| ---------------------------------------------------------------------- | ----------------- | -------------------------------------------- |
| Series, import function, held sales, pgTAP                             | 4                 | Written and tested on the parked branch      |
| Embedded database, menu copy, journal, sell and send logic             | 6                 | Written with unit tests on the parked branch |
| Fit to "print before payment" (printed, unpaid bills in the queue)     | 3                 | To do                                        |
| Till screens: sell offline, unsent count, Needs attention, the setting | 5                 | To do                                        |
| Installer: ship and update the embedded database                       | 2                 | Partly                                       |
| Failure tests: power cut, kill, network cut at each step, 200 carts    | 4                 | Partly                                       |
| One-day trial on one till, then fixes                                  | 3                 | To do                                        |
| **Total / still to do**                                                | **27 / about 17** |                                              |
| Later: UPI and card as "taken, not verified"                           | 4                 | To do                                        |

The parked work is on the local branch `feat/offline-billing`. It is not connected to any screen and not applied to production. It was started before this review and would have to be brought up to date with the current code.

## Risks

| Risk                                             | How bad  | What limits it                                                                               |
| ------------------------------------------------ | -------- | -------------------------------------------------------------------------------------------- |
| The accountant refuses a second series           | Stops it | Ask before any more work                                                                     |
| PC destroyed with unsent sales                   | High     | Second copy of the queue in the backup folder; sales are sent within seconds of reconnecting |
| The two Postgres versions calculate differently  | High     | 200-cart comparison in every release; recalculation at import                                |
| A cashier pulls the cable to avoid online checks | Medium   | No voids, refunds or manager discounts offline; offline sales are listed for the owner       |
| Prices on the till are old                       | Medium   | The age of the copy is on screen; no offline sales with a copy older than 7 days             |
| Somebody edits the queue file                    | Medium   | Encrypted for this Windows user; recalculated; prices compared with the menu                 |
| More code in the most sensitive place            | Medium   | Off by default, one till first, and it can be switched off by the owner                      |

## Plan

Each phase ends with a decision. Stopping after any of them leaves the app as it is today.

1. **Questions (no code).** The accountant's answers, and a second internet line for a month. Note how often and how long the internet is really down. Stop here if that solves it.
2. **Ledger.** The migration on a Neon test branch, then on production with the owner's approval. Nothing uses it yet.
3. **Cash sales offline**, behind a setting that is off. Takeaway, Non-AC, and AC bills paid at once.
4. **Failure tests and a one-day trial** on one till, with the owner checking every imported bill against the paper.
5. **Switch on.** Compare a month of imported bills with the shift reports.
6. **UPI and card**, only if phase 5 shows they are needed.

## Decisions needed

1. Owner: try a second internet line first?
2. Accountant: a second series for offline bills, and the 17-character numbers.
3. Owner: cash only in the first version?
4. Owner: the sentence in `AGENTS.md` that allows the same SQL functions to run in the till.
