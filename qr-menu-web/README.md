# Annamithra guest menu

The phone menu for a table QR, in AC and Non-AC rooms. Each table shows the
prices of its own room. It is not the POS. Dishes are read from the
same Neon menu the POS edits. Nothing on this site can add or change a dish.

## Run

```sh
cd qr-menu-web
pnpm install
cp .env.example .env.local
pnpm dev
```

Set `DATABASE_URL` to the POS Neon pooled URL, `NEXT_PUBLIC_APP_URL` to this
site's public origin (no trailing slash), and `NEXT_PUBLIC_NEON_STORAGE_URL`
to the **full** `https://…` storage origin the POS uses for dish photos
(same value as `AWS_ENDPOINT_URL_S3`). Do not set it to `$AWS_ENDPOINT_URL_S3`
on Vercel — that is left unexpanded and every dish photo breaks.

Open `/menu/<table name>?token=<qr_token>`.

## Dish photos

Owners add photos in the POS (Menu > Items > Add photo). They are shrunk before
upload. A dish without a photo shows its first letter.

If **no** photo shows on the live menu, open `/api/public/menu?table=…&token=…`
and look at an `imageUrl`. It must start with the POS's `AWS_ENDPOINT_URL_S3`.
The POS's menu editor makes the same check and shows a warning (see
`docs/qr-menu-images.md`). On 7 December 2026 the live site used `https://s3.ap-southeast-1.amazonaws.com/neon-storage`,
a bucket that does not exist, so every photo failed. Fix
`NEXT_PUBLIC_NEON_STORAGE_URL` in this project's Vercel settings, then redeploy.

## Deploy

Import this repository in Vercel and set the root directory to `qr-menu-web`.
Set the three variables above. The POS itself is not deployed from this folder.

If Vercel shows a cron-limit error, make sure this project uses
`qr-menu-web/vercel.json` (this file has no crons). The cron jobs in the
repository root `vercel.json` belong only to the POS project.

QR codes must use `NEXT_PUBLIC_APP_URL`. If that domain changes later, download
and print the table QR codes again.

The POS already refreshes open bills and the kitchen through Neon Realtime, so
an order placed here shows up without restarting the counter.
