# Dish photos on the QR menu

## Why guests see no photos

**Cause: one wrong setting on the guest menu's hosting (Vercel, project `annamithra-menu`).** `NEXT_PUBLIC_NEON_STORAGE_URL` there is a full address, so nothing reports an error, but the bucket it names does not exist.

Checked on 8 December 2026 on the live site, with a real AC table and a real item that has a photo:

| Address of the same photo                                                                          | Answer                |
| -------------------------------------------------------------------------------------------------- | --------------------- |
| What `menuImageUrl` gives guests: `https://s3.ap-southeast-1.amazonaws.com/neon-storage/menu/…`    | **404**               |
| The POS's address: `https://br-noisy-bar-bifyicu9.storage.c-5.ap-southeast-1.aws.neon.tech/menu/…` | **200**, `image/jpeg` |

The upload, the stored path, the bucket's public access and the guest page are all fine.

**Fix (owner, about two minutes).** In Vercel open `annamithra-menu` > Settings > Environment Variables. Set `NEXT_PUBLIC_NEON_STORAGE_URL` to `https://br-noisy-bar-bifyicu9.storage.c-5.ap-southeast-1.aws.neon.tech`, then redeploy. No code change is needed, and no photo has to be uploaded again.

## How a wrong setting is reported now

- **Menu editor in the POS.** After it opens, the POS asks the guest menu for one table, as a phone does, and compares the address of one photo with its own. If they differ, it shows "Guests cannot see dish photos" with the exact value to set (`src/lib/menu/guest-photos.ts`). It also warns when the POS's own address is missing. It says nothing when it cannot tell: no internet, no AC table, or no item with a photo.
- **POS server log.** The same text, once, starting with `[menu]`.
- **Guest menu log.** One `[photos]` line when its own address is missing or is not a full address.

## How photos work

- **Upload** (Menu > Items): the browser shrinks the photo to at most 1200 px and aims for under 200 KB, as WebP or JPEG (`src/lib/menu/photo.ts`). The owner can pick a file up to 20 MB and sees it before saving. The server then applies `menuImageError`: JPEG, PNG or WebP, up to 2 MB.
- **Missing photos:** the menu list has a "No photo (n of m)" filter, and Add photo on each row.
- **Guest menu:** a fixed 88 × 88 px square, loaded only when scrolled near, with the dish name as alt text. A dish without a photo, or with one that fails to load, shows its first letter in the same space.
