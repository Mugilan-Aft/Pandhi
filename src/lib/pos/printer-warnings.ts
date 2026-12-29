/**
 * What the printer settings warn about. Windows names a second printer of
 * the same model "X (copy 1)", which is easy to mix up, so the owner is
 * told to rename both.
 */
export const NO_KITCHEN_PRINTER_WARNING =
  "No kitchen printer is chosen. KOTs wait, and the till asks before it prints one at the counter.";

export function printerWarnings(input: {
  /** The chosen bill printer; null is the Windows default. */
  bill: string | null;
  defaultName?: string | null;
  /** The chosen kitchen printer; null when none is chosen. */
  kitchen: string | null;
  /** The owner chose to print KOTs on the bill printer. */
  kitchenOnBill?: boolean;
  installed: readonly string[];
}): string[] {
  const warnings: string[] = [];
  const bill = input.bill ?? input.defaultName ?? null;
  if (input.kitchen === null && !input.kitchenOnBill) {
    warnings.push(NO_KITCHEN_PRINTER_WARNING);
  }
  if (
    input.kitchen !== null &&
    bill !== null &&
    input.kitchen.toLowerCase() === bill.toLowerCase()
  ) {
    warnings.push(
      `Bills and KOTs both print on "${bill}". Choose a different kitchen printer.`,
    );
  }
  const copy = input.installed
    .map((name) => /^(.*) \(copy \d+\)$/i.exec(name))
    .find((match) => match && input.installed.includes(match[1] ?? ""));
  if (copy) {
    warnings.push(
      `Two printers of the same model show as "${copy[1]}" and "${copy[0]}". Rename them in Windows to "Bill printer" and "Kitchen printer", then choose again.`,
    );
  }
  return warnings;
}
