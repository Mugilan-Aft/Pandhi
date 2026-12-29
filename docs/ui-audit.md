# UI audit

Shared kit only: SectionCard, StatusPill, TableTile, CategoryCard, and the restaurant theme tokens. No per-screen colours or radii.

Search (application code, excluding `src/themes/`):

- Hardcoded hex: none. Palette hex lives in `src/themes/restaurant.ts`. Generated tokens live in `src/themes/built/restaurant.css`.
- Inline `style={{}}`: none.
- Pixel radii: none. Print stylesheets use `1px` only to clip the off-screen print root, not as a radius.

## Screens

- [x] Point of sale
- [x] Admin dashboard
- [x] Floor map
- [x] Captain
- [x] Bill history (reports and bulk bills)
- [x] Audit log
- [x] Inventory
- [x] Purchasing and purchase order
- [x] Customers and loyalty
- [x] Shifts
- [x] Expenses
- [x] Attendance
- [x] Reports
- [x] Reconciliation
- [x] Aggregator channels
- [x] Menu
- [x] Staff and settings
- [x] Login
- [x] Offline
- [x] Forbidden
- [x] Customer QR menu
- [x] Public bill link
- [x] Component kit

## What each screen uses

- Shell (Dec 2026 redesign, see `docs/design-spec.md`): white top bar and icon rail on the grey page. The current rail item is tint, inset bar and bold text, never colour alone.
- Forms: outlined pill inputs from the theme (`--radius-full`, `--color-border`, `--color-background-surface`, `--size-element-md`) inside white SectionCards on the grey page.
- POS: category chips, round dish photos, order panel with orange Hold and green Continue. Checkout is one popup: bill summary left, payment right. Green uses `--color-confirm` with white text (5.25:1); text on orange is dark (6.25:1).
- Floor map and captain tables (AC rooms only): table tiles with a table block, status pill and a status bar along the bottom, plus a legend. Free is success, occupied is error, bill requested is warning, reserved is neutral. Each pill is colour, icon, and text.
- Customer QR menu: the same cards and pill inputs, coloured by `themeForRestaurant` from the restaurant brand settings.

## Accessibility

Lighthouse accessibility, signed in as the Annamithra owner, 26 Nov 2026:

- `/pos` 100
- `/admin/dashboard` 98
- `/login` 100

The floor map is the dialog on `/pos`. Opened in the browser, the tiles read "H1, Occupied", "H2, Free", and "H3, Free", each with a status pill (colour, icon, and text).

After the redesign, `/pos` and the checkout popup were checked in the browser at 1366×768 and 1280×800 with the keyboard: add item, F8, choose Non-AC, type cash received, Enter settles, the bill prints, Enter starts a new order. Lighthouse scores above predate the redesign; rerun them.

Screenshot coverage is `e2e/ui-screenshots.spec.ts`: point of sale, dashboard, floor map, and the kitchen board in light and dark. It skips when no Neon test branch is configured (`.env.e2e`), the same gate as the other end-to-end tests.
