# Text, button and icon hierarchy

Rules for every staff screen. They are set once in the theme
(`src/themes/restaurant.ts`) and the type tokens (`src/app/globals.css`), so
pages use components and tokens, never one-off sizes.

## Type scale

| Kind of text                             | Size / weight   | Token                                    |
| ---------------------------------------- | --------------- | ---------------------------------------- |
| Page title (top bar, popup titles)       | 20 / 600        | `--type-page-title`                      |
| Section title (card titles, floor names) | 16 / 600        | `--type-section`, Astryx heading 2       |
| Field label                              | 13 / 500        | Astryx `--text-label-size`               |
| Helper text                              | 12 / 400, muted | Astryx `--text-supporting-size`          |
| Body                                     | 14 / 400        | Astryx `--text-body-size`, `--type-body` |
| Table header                             | 12 / 600        | `--type-table-header`                    |
| Button                                   | 14 / 500        | theme `button` component                 |
| Badge                                    | 12 / 600        | theme `badge` component                  |

- Nothing is smaller than 12px.
- Text contrast is at least 4.5:1 against its background (checked with axe on
  every page at 1366x768; see `e2e/contrast.spec.ts`).
- The checkout popup keeps its own scale (title 20/600, Payable 32/700, Total
  24/700, buttons 15/600) for the till; see `docs/prompts`.

## Buttons

- One primary (filled) button per view or card: the main thing to do there.
- Secondary: outlined. Tertiary: a text button.
- Destructive: red outline. A red fill only inside the confirmation dialog.
- Labels are verbs that name the object: "Add item", "Save profile", "Run
  report". The icon goes before the label.

## Tabs and legends

- Navigation tabs (Sales | Dashboard | ..., Stock | Purchasing | ..., Floor |
  Requests) are equal width. The current one uses the same tint and bar as
  the selected sidebar item. No check icon. Check icons belong to choice
  buttons only.
- One row of tabs per view. The sidebar handles moving between pages.
- Status legends (Free / Occupied / Bill requested) use the same status pill
  as the table tiles: an icon, a colour and the state name. Status is never
  shown by colour alone.

## Words

- "Click", never "Tap", in UI text.
- Dates show as DD/MM/YYYY and are stored as YYYY-MM-DD.
- "All terminals", "All staff" instead of an empty "Select...".

## Audit, December 2026

| Page               | Element                                                            | Issue                                                                                      | Fix                                                                                                                                                                 |
| ------------------ | ------------------------------------------------------------------ | ------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| All                | Body, labels, helper text                                          | Body 16, labels the same size as body, helper text close to labels                         | Theme roles: body 14, label 13/500, helper 12 muted                                                                                                                 |
| All                | Page title, popup titles                                           | 22/700                                                                                     | 20/600                                                                                                                                                              |
| All                | Card titles                                                        | 18/600, far above field labels                                                             | 16/600                                                                                                                                                              |
| All                | Table headers                                                      | Body size; "Select" and "Image" wrapped mid-word on Menu                                   | 12/600, no wrapping; Select column widened                                                                                                                          |
| All                | Buttons, badges                                                    | Buttons 600 weight; badge size from the base                                               | Buttons 14/500, badges 12/600                                                                                                                                       |
| All                | Header count badge                                                 | 11px                                                                                       | 12px (nothing under 12)                                                                                                                                             |
| All                | Section tab rows (Reports, Inventory, Menu, Purchasing, Customers) | Orange filled buttons, some with a check, same weight as actions                           | Equal-width tabs; the current one uses the sidebar tint and bar, no check                                                                                           |
| Tables             | Tab rows                                                           | Two stacked rows ("Tables, Floor & Tables" and "Floor, Requests"), both orange with checks | One row: Floor, Requests (n); the sidebar handles Floor & Tables                                                                                                    |
| Tables             | Manage tables                                                      | On its own row                                                                             | Secondary button on the tab row, right                                                                                                                              |
| Tables             | Floor name                                                         | Body text                                                                                  | Section title 16/600                                                                                                                                                |
| Tables             | Status legend                                                      | Badges that looked like buttons                                                            | Coloured dot and word                                                                                                                                               |
| Tables             | Table tile                                                         | Name at body weight                                                                        | Name 18/700; details muted                                                                                                                                          |
| Tables, Attendance | Instructions                                                       | "Tap a table..." / "Tap your card..."                                                      | "Click a table to open its bill." / "Click your card..."                                                                                                            |
| Reports            | Filters                                                            | Stacked full-width fields; From and To typed as YYYY-MM-DD                                 | One wrapping toolbar: Report, Date range (Today, Yesterday, Last 7 days, This month, or pick dates; DD/MM/YYYY shown, YYYY-MM-DD sent), Terminal, Staff, Run report |
| Reports            | Terminal, Staff                                                    | Empty "Select..."                                                                          | "All terminals", "All staff"                                                                                                                                        |
| Reports            | Buttons                                                            | Run report full width; "CSV", "XLSX", "GST CSV", "Bulk bills"                              | Run report primary at its own width; "Export CSV", "Export Excel", "Export GST CSV" secondary; "Open bulk bills" as a text button                                   |
| Settings           | Currency, Time zone                                                | Unlabelled read-only text                                                                  | Labelled read-only fields                                                                                                                                           |
| Settings           | Save button                                                        | "Save settings"                                                                            | "Save profile"                                                                                                                                                      |
| Inventory          | Actions                                                            | "Receive", "Adjust"                                                                        | "Receive stock", "Adjust stock" (one primary)                                                                                                                       |
| Floor & Tables     | Selected floor                                                     | A filled orange button beside "Add floor" (two primaries in one card)                      | Tinted outline and bold text; "Add floor" is the one primary                                                                                                        |

Contrast: axe `color-contrast` on POS, Tables, Menu, Inventory, Reports,
Settings, Dashboard, Customers, People, Floor & Tables, Expenses, Purchasing,
Audit log, Shifts and Kitchen at 1366x768 found no failures and nothing it
could not measure.
