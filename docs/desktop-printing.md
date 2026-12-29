# Desktop till printing

Bills and KOTs print as raw ESC/POS on an 80 mm roll printer. The browser posts a pre-formatted slip to `POST /api/print/receipt`. After the session check, the server builds the bytes (`src/lib/pos/escpos.ts`: Tamil lines and the logo as GS v 0 rasters) and spools them to Windows with the RAW datatype.

## What was measured (December 2026)

**Machine:** Windows 10 Pro 19045, PowerShell 5.1, a **non-admin** user, Defender real-time protection on, no AppLocker rules. The default printer is `PSF-307` (POS80ENG driver, USB001).

**Method:** each job was RAW `ESC @` only (printer initialise), so it went through the whole spooler path without printing paper. Each case was run cold, 7 times, as the route runs it: a new `powershell.exe` with the original script, including `Add-Type` of the C# `WritePrinter` wrapper. The CPU was at 100% from other work during the main run, so the minimums are the useful floor. An earlier run on a quieter machine is shown for comparison.

| Step (cumulative)                                  | Quiet machine, median | Loaded machine, min / median |
| -------------------------------------------------- | --------------------- | ---------------------------- |
| `powershell.exe` start only                        | 0.49 s                | 0.79 / 0.92 s                |
| + `Get-CimInstance Win32_Printer` (default lookup) | 1.21 s                | 2.47 / 3.21 s                |
| + `Add-Type` compile (csc, Defender scan)          | 1.78 s                | 3.38 / 4.14 s                |
| Full current path, to the printer                  | n/a (harness bug)     | 4.07 / 4.48 s                |
| Full path, `-ExecutionPolicy Restricted`           | n/a                   | 3.08 / 3.77 s                |

**Findings:**

- **Every print costs 1.8–4.5 s before the first byte reaches the spooler.** About 1.3 s of that (0.6 s quiet) is PowerShell starting and querying WMI. Another 0.5–0.9 s is `Add-Type`, which runs `csc.exe` and has Defender scan the new DLL. Nothing is cached between prints, because each print is a new process.
- **Execution policy does not matter here.** `Restricted` (the Windows client default) does not apply to `-Command` strings.
- **Constrained Language Mode blocks printing entirely.** In a ConstrainedLanguage session, `Add-Type` fails with "Definition of new types is not supported in this language mode". AppLocker or WDAC script enforcement puts PowerShell in that mode, so on such a till every bill print fails. (The per-process `__PSLockdownPolicy` variable is ignored by PowerShell 5.1; the mode was switched inside the session instead.)
- **A successful spool does not mean the bill printed.** With the printer unplugged, Windows still reported it `Normal`, and 21 test jobs queued without error. The spooler cannot report a missing USB roll printer. The till can only report what it knows: no printer, a non-roll printer, or a spool call that failed.

## Chosen design

**Native `WritePrinter` in the Tauri shell, run as a short-lived helper mode of the shell's own `.exe`.**

- **Helper modes.** `annamithra-pos.exe --pos-print [<printer>]` reads the RAW bytes on stdin and spools them with `OpenPrinterW` / `StartDocPrinterW` (RAW) / `WritePrinter`. `annamithra-pos.exe --pos-printers` lists the installed printers. Each prints one JSON line and exits. `main.rs` handles these flags before Tauri starts, so no window opens.
- **How the server reaches it.** The shell passes its own path to the server as `POS_SHELL_EXE`. The print route keeps its session check, builds the same ESC/POS bytes, and spawns the helper with the bytes on stdin (arguments as an array, no shell).
- **Why not a loopback HTTP bridge in the shell.** It would need a listener and a shared secret, and any process on the PC could try it. The helper mode has no listener. It grants nothing a local user process cannot already do: spooling RAW to a local printer needs no privilege.
- **Why not a separate `printer.exe`.** That is another binary to bundle and sign. The shell `.exe` is already installed and trusted.
- **Why not keep PowerShell.** The latency, plus a hard failure under Constrained Language Mode or AppLocker.
- **Development fallback.** With no shell (`pnpm dev`), the server falls back to the old PowerShell path, which now also honours the chosen printer.

**Choosing the printer.** The owner picks the bill printer by name in Settings > Restaurant > Printer:

- The list comes from the helper.
- The choice is saved as `printer.json` in the app config folder (`%APPDATA%\com.annamithra.pos\`), whose path the shell passes as `POS_CONFIG_DIR`. It is not stored in the database because it belongs to that PC.
- With no choice, the Windows default printer is used. Once a printer is chosen, only that printer is used: if it is no longer installed, the bill is not printed and the till says "not installed" (`PRINTER_MISSING`).
- "Test bill printer" sends the ruler slip through the same path, headed with the printer's name.

**Errors**, shown to the cashier as plain sentences:

| Code           | When                                                                                                                  | Message                                                                                           |
| -------------- | --------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------- |
| `NO_PRINTER`   | No printer chosen and no Windows default (or none installed)                                                          | No bill printer is set up. Choose the 80 mm printer in Settings > Restaurant > Printer.           |
| `NOT_ROLL`     | The target is PDF, XPS, OneNote or Fax (by name or driver), or uses the `PORTPROMPT:`, `nul:` or `SHRFAX:` port       | "<name>" is not a receipt printer. Choose the 80 mm printer in Settings > Restaurant > Printer.   |
| `SPOOL_FAILED` | `OpenPrinter`, `StartDocPrinter` or `WritePrinter` failed, or wrote fewer bytes than sent (Windows error code logged) | The bill could not be sent to "<name>". Check that it is switched on and connected, then reprint. |

**The kitchen printer** is a second choice in the same `printer.json` (`kotPrinter`). The browser says only "bill" or "kot"; the server picks the printer. With none chosen, a KOT is refused (`NO_KITCHEN_PRINTER`) until the owner chooses one or chooses the bill printer. See [kitchen-printing.md](kitchen-printing.md).

**A printer never blocks a payment.** The bill prints before payment ([print-before-payment.md](print-before-payment.md)). If that fails, the till shows why, logs it as not printed, and takes the payment. A bill can be reprinted from Order complete ("Reprint (R)") and, new here, from Reports > Bills ("Reprint bill") at any later time.

**Bytes unchanged.** `buildEscPosSlip` still builds every byte in Node. The helper writes them verbatim, so the ESC/POS output and the Tamil footer raster stay byte-identical. The existing escpos and raster tests cover this, and a new test checks that the helper receives exactly those bytes.

## Result

Measured through the real server code (`printSlip`) on the same PC. The slip had a Tamil footer raster, and the job was removed from the queue after each run:

| Path                               | Per print   | Bytes queued by Windows |
| ---------------------------------- | ----------- | ----------------------- |
| Native helper (`--pos-print`)      | 0.25–0.29 s | 2072                    |
| PowerShell + `Add-Type` (dev only) | 1.7–1.9 s   | 2072                    |
| `buildEscPosSlip` output           | n/a         | 2072                    |

Of the helper's time, about 70 ms is process start and about 70 ms is listing printers. The rest is the spooler itself (open, start document, write, end), which any approach pays. The first run of a newly installed `.exe` is slower once, while Defender scans it.

The helper also returned `NOT_ROLL` for "Microsoft Print to PDF" and "Send To OneNote 2013", and fell back to the default when the chosen printer was not installed (`fellBack: true`, logged). It refused an empty job.

**Not exercised live:**

- `SPOOL_FAILED` from a real spooler error. It is covered by unit tests of the error mapping.
- `NO_PRINTER` with no Windows default at all. Covered by unit tests.
- Paper output: the printer was unplugged during testing, which is how the "spooled is not printed" finding came about.

## Two printers: bills and KOTs (December 2026)

KOTs print only on the kitchen printer; bills only on the bill printer.

### What already existed

| Part                                                 | State before this change                                                                                                                                                                               |
| ---------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `printer.json` (`printer-config.ts`)                 | `billPrinter`, `kotPrinter`, `kotOnBillPrinter`, `kotCols`, `kotSince`, `kotNonAcSince`                                                                                                                |
| `PrintRequest.kind` (`print-bridge.ts`)              | `bill`, `kot`, `test`, `test-kot`. The browser says only what the slip is; the server picks the printer.                                                                                               |
| `/api/print/receipt`, `printSlip`                    | KOTs on the chosen kitchen printer exactly (`--pos-print-exact`). A missing kitchen printer was an error, never another printer.                                                                       |
| Desktop KOT queue (`kot-queue.ts`, `kot-service.ts`) | One queue in the till's server. KOTs when the order is placed, QR arrival KOTs, items added later, `REPRINT` after a crash, `CANCELLED` on void, retries every 10 seconds. All on the kitchen printer. |
| `printing.rs`                                        | Matches the whole printer name (upper and lower case alike), so "X" never matches "X (copy 1)".                                                                                                        |
| Settings                                             | Two pickers, "Test print" and "Test kitchen print", a warning when no kitchen printer is chosen or it is the bill printer.                                                                             |

### What was wrong, and what changed

| Gap                                                                                                      | Change                                                                                                                                                                                            |
| -------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| A chosen bill printer that was removed fell back to the Windows default without telling anyone.          | Once a printer name is set, bills use it exactly too. Removed: the bill is not printed and the till shows "not installed". Payment goes on.                                                       |
| `pnpm dev` (no settings folder) printed a KOT on the default printer when no kitchen printer was chosen. | Refused everywhere (`NO_KITCHEN_PRINTER`).                                                                                                                                                        |
| Test slips did not say which printer they were.                                                          | They start with `BILL PRINTER TEST` or `KITCHEN PRINTER TEST` and `Printer: <name>`. Buttons: **Test bill printer**, **Test kitchen printer**.                                                    |
| No warning on the bill printer card when both pickers named the same printer; nothing about "(copy 1)".  | Both cards warn (`printer-warnings.ts`): same printer for both, no kitchen printer, and two printers of one model, with a hint to rename them in Windows to "Bill printer" and "Kitchen printer". |
| A browser till printed its KOTs after the bill, and not at all when the bill printer failed.             | KOTs print as soon as the order is saved. `shouldPrintKotAtSettlement` is now `printsKot`: takeaway and dine-in (AC and Non-AC) print a KOT; delivery and aggregator do not.                      |

Not changed: the kitchen display is gone, so every takeaway, AC and Non-AC order prints a KOT. No order type is left without a kitchen signal.

### Tests

`src/lib/pos/print-routing.test.ts` runs the real KOT queue and the real `printSlip` on a fake spooler that records the printer and the kind of slip: counter order, held order settled later, QR arrival KOT, KOT reprint, bill reprint, cancelled order.

### Setting up two printers

1. Install both printers in Windows. If they are the same model, rename them in Windows to "Bill printer" and "Kitchen printer".
2. Settings > Restaurant: choose **Bill printer** and press **Save printer**; choose **Kitchen printer** and press **Save kitchen printer**.
3. Press **Test bill printer** and **Test kitchen printer**. Each slip says which printer it is.

## Reprint and the register

- Order complete keeps "Reprint (R)". Reports > Bills now has "Reprint bill" for any settled bill: it loads the bill with the same `loadReceipt` as the register and prints the same slip.
- Fixed while checking this: the register never cleared its `printJob` after a sale. Until the page was reloaded, that kept QR-order arrival KOT printing paused and routed table requests to a new tab. "New order" now clears it.
