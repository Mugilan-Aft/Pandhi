# Desktop till: staying signed in and opening without internet

Desktop build only. The web app behaves as before.

## Before this change (tested)

- A sign-in lasts 7 days (`session_token` cookie) and Neon Auth extends it as it is used.
- Offline, the till stopped opening after about 15 minutes. The signed session copy that [auth-sessions.md](auth-sessions.md) relied on is a cookie that the browser itself deletes after 5 minutes, the Data API token lasts 15, and every staff page reads the staff row from Neon.

## Staying signed in

A till that is used online at least once in 7 days stays signed in. After 7 days without it, it asks for the password once.

This was not true before. Neon Auth extended the session as it was used, but the cookie on the PC kept its first date, so every till signed out 7 days after the password was typed. Each page the till opens now renews that cookie (`keepSignedIn` in `src/lib/auth/proxy.ts`). The web app still has the old behaviour.

**No password-free renewal.** Neon Auth can start a session without a password only through an admin account, which can also reset anyone's password. Keeping that on every till is a worse risk than typing a password after a week away, so it is not done. This also makes a separate device secret and device list unnecessary.

The cookie has a fixed end date (`Max-Age`), so it survives closing the app; a cookie without one is dropped when the app closes. `src/lib/auth/proxy.test.ts` checks this, and the owner's screens ask for the password after idle time ([auth-sessions.md](auth-sessions.md#owner-screens-ask-for-the-password-again)).

## Opening without internet

| Piece        | What it does                                                                                                                                            |
| ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Vault        | Files in `%APPDATA%\com.annamithra.pos\offline\`, encrypted with AES-256-GCM. The key is protected by Windows (DPAPI) for this Windows user on this PC. |
| Staff record | After each successful online check: user, role, restaurant, name, time, and a hash of the session cookie. Never a password, a PIN or a token.           |
| Page data    | The menu, rooms, tables and settings the POS page last loaded.                                                                                          |
| Reachability | The local server tests a connection to Neon Auth. It does not rely on Windows or the browser saying "online".                                           |

Offline, a staff member is accepted only when **all** of these hold:

1. The browser sends the same session cookie that was last verified online.
2. That check was at most **7 days** ago.
3. The PC's clock has not been moved back.
4. The vault opens, which it does only for this Windows user on this PC. A copied folder is useless elsewhere.

Offline, only the POS page opens. Everything else says it needs the internet. The banner shows when the data was last synced.

## Taking access away

- **Sign out** deletes the staff record and the saved page data, online or offline.
- **A staff member made inactive** (Team screen) loses access at the till's next online check. Until that check, an offline till can keep working for up to 7 days. That is the price of working offline.
- **A lost or stolen PC:** make the staff who used it inactive, or reset access by giving them new accounts. Also change the keys in the till's `.env`: that file holds the database password, which matters more than any session.

## Not included

- **IndexedDB.** The menu and settings are kept in the encrypted vault above, not in the browser's IndexedDB: the pages are made by the local server, and IndexedDB is not encrypted.

- **Changing the cashier offline.** Signing in needs the internet, because only Neon Auth can check a password.

## How it was checked

On a Neon test branch, with a production build, a real sign-in and the local server cut off from the network:

- closed and reopened with no internet: the POS opened signed in, in about 5 seconds, with the whole menu;
- the banner appeared and went away by itself when the connection dropped and returned;
- Tables said it needs the internet and did not sign anyone out;
- signing out offline removed the record, the saved data and the cookie;
- a sign-in with 2 days left went back to 7 days, in Neon and on the PC;
- a staff member made inactive was locked out, and pulling the internet did not let them back in.

A copied folder, a clock moved back and the 7-day limit are covered by unit tests.
