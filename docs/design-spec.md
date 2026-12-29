# Design spec — counter POS

Reference: the "Resto POS" case study (home, add customer, select tables,
hold order, offline order, payments). Only a 184×1159 px copy was available,
so layout follows it and colours were sampled from it. Replace with
measurements from full-resolution screenshots in
`docs/design-reference/resto/` when they are added. Use our own restaurant
name and logo, never the reference's name or photos.

## Palette (theme layer: `src/themes/restaurant.ts`)

| Role             | Value                 | Notes                                                                      |
| ---------------- | --------------------- | -------------------------------------------------------------------------- |
| Page             | `#F4F5F7`             | light grey behind cards                                                    |
| Surface          | `#FFFFFF`             | top bar, rail, panels, cards                                               |
| Primary (orange) | `#F47B20`             | selected chips and tabs, Hold, + buttons; text on it is dark (6.25:1)      |
| Accent strong    | `#C2560A`             | focus ring, prices, current rail icon (4.54:1 on white)                    |
| Accent tint      | `#FFF1E6`             | current rail item background                                               |
| Confirm (green)  | `#0F7D34`             | Continue, Complete payment, New order, payable amount; white text (5.25:1) |
| Danger           | `#E5484D`             | occupied, remove                                                           |
| Text / muted     | `#1C1C1C` / `#5E6468` |                                                                            |

Status is never colour alone: pills carry an icon and a word, the current
rail item has a tint, an inset bar and bold text.

## Layout

- **Shell:** white top bar (logo and restaurant name, page title, search,
  service requests, notifications, user chip) over a white icon rail with
  small labels and the page card.
- **POS home:** category chips and product search on one row, dish grid
  (4 columns on a laptop, 3 on a 10-inch tablet) with round photos, then the
  order panel: lines with steppers, Payable amount, orange Hold (F2) and
  green Continue (Enter).
- **Checkout popup:** bill summary on the left. On the right: customer
  (search or add), where the guest eats (AC table / Non-AC / Takeaway),
  Payable amount, Split payment, Cash / UPI / Card, amount received with
  keypad and quick cash, Remaining or Change, Complete payment. Then the
  bill prints by itself and Order complete offers New order (Enter).
- **Tables (AC and Non-AC rooms):** white tiles with a table block, status pill,
  room and seats, and a status bar along the bottom; legend above.

## Type, radius, spacing

Plus Jakarta Sans. Cards 16px radius, inputs and chips fully rounded.
Spacing from Astryx tokens (`--spacing-*`).
