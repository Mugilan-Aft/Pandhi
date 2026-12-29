# Icons

One icon system: `AppIcon` in `src/components/icons/app-icon.tsx`. It renders
through the Astryx `<Icon>`, so size and colour come from the theme. Where
Astryx draws a concept, its icon is used; a small curated set in the same file
fills the gaps (24px grid, 1.75 stroke, round caps and joins, `currentColor`).
No other inline SVG icons exist in the app.

Sizes: `sm` 16px in buttons and badges, `md` 20px in the sidebar, `lg` 24px in
empty states. Icon and label sit 8px apart. Every icon-only button has an
`aria-label` and a tooltip; sidebar entries show their label as a tooltip after
150 ms, expanded or collapsed.

## Destinations

| Destination        | Icon                                   | Source                                 |
| ------------------ | -------------------------------------- | -------------------------------------- |
| POS                | receipt (`pos`)                        | curated                                |
| Tables             | table with chairs (`tables`)           | curated                                |
| Kitchen            | chef hat (`kitchen`)                   | curated                                |
| Menu               | open book (`menu`)                     | curated                                |
| Inventory          | stacked boxes (`inventory`)            | curated                                |
| Customers          | person with a heart (`customers`)      | curated                                |
| Team / People      | group of people (`team`)               | curated                                |
| Reports            | bar chart (`reports`)                  | curated                                |
| Bills              | document with lines (`bills`)          | curated                                |
| Dashboard          | layout grid (`dashboard`)              | curated                                |
| Settings           | cogwheel (`settings`)                  | curated                                |
| Restaurant profile | storefront (`restaurant`)              | curated                                |
| Floor & Tables     | floor plan (`floors`)                  | curated                                |
| Shifts             | clock (`shifts`)                       | Astryx `clock`                         |
| Attendance         | calendar with check (`attendance`)     | curated                                |
| Purchasing         | truck (`purchasing`)                   | curated                                |
| Expenses           | wallet (`expenses`)                    | curated                                |
| Channels           | globe (`channels`)                     | curated                                |
| Audit log          | shield with check (`audit`)            | curated                                |
| Reconciliation     | balance scale (`reconciliation`)       | curated                                |
| Collapse / Expand  | double chevrons (`collapse`, `expand`) | Astryx `chevronsLeft`, `chevronsRight` |
| Sign out           | log-out arrow (`signOut`)              | curated                                |

## Actions

| Action          | Icon                                     | Source                                                        |
| --------------- | ---------------------------------------- | ------------------------------------------------------------- |
| Add             | plus (`add`)                             | curated                                                       |
| Remove one      | minus (`remove`)                         | curated                                                       |
| Edit            | pencil (`edit`)                          | curated                                                       |
| Delete          | trash (`delete`)                         | curated                                                       |
| Search          | magnifier (`search`)                     | Astryx `search`                                               |
| Close           | x (`close`)                              | Astryx `close`                                                |
| More            | three dots (`more`)                      | Astryx `moreHorizontal`                                       |
| Notifications   | bell (`notifications`)                   | curated                                                       |
| Requests        | concierge bell (`requests`)              | curated                                                       |
| Filter          | funnel (`filter`)                        | Astryx `funnel`                                               |
| Choice selected | check (`check`)                          | Astryx `check`; choice buttons only, never on navigation tabs |
| Kitchen sound   | speaker on / off (`soundOn`, `soundOff`) | curated                                                       |
| Grid / list     | columns (`columns`)                      | Astryx `viewColumns`                                          |

Dishes without a photo show their category's icon (`drink`, `dessert`, or
`cutlery`; `dish` where no category is known) on a tinted circle the same 96px
as the photos.

## Removed

- `src/components/staff/nav-icon.tsx`: hand-drawn paths in a second system.
  Settings looked like a sun, Menu like a hamburger, and Menu, People and
  Settings shared one glyph.
- `src/components/staff/bell-icon.tsx`, `requests-icon.tsx`, `refresh-icon.tsx`
  (unused).
- `src/app/(staff)/pos/register-parts/glyphs.tsx`: `Glyph` and `TrashIcon`.
- Inline SVGs: the sidebar's `Chevron` and `SignOutIcon`, the kitchen's
  `SoundOnIcon` and `SoundOffIcon`, and the dish placeholder in `DishPhoto`.

## Still drawn separately

- `admin/dashboard/sales-chart.tsx` and `score-gauge.tsx` draw charts, not
  icons.
- Some screens still call the Astryx `<Icon>` directly for Astryx glyphs
  (status icons on the kitchen board and attendance). That is the same system
  `AppIcon` is built on.
