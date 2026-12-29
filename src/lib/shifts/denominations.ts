import { rupeesToPaise } from "@/lib/money/rupees";
import type { CashDenominations } from "@/lib/shifts/schema";

export type DenominationCounts = {
  n500: string;
  n200: string;
  n100: string;
  n50: string;
  n20: string;
  n10: string;
  coins: string;
};

export const emptyDenominationCounts: DenominationCounts = {
  n500: "",
  n200: "",
  n100: "",
  n50: "",
  n20: "",
  n10: "",
  coins: "",
};

function parseWholeCount(raw: string): number | null {
  const trimmed = raw.trim();
  if (trimmed === "") {
    return 0;
  }
  if (!/^\d+$/.test(trimmed)) {
    return null;
  }
  const value = Number(trimmed);
  return Number.isSafeInteger(value) && value >= 0 ? value : null;
}

export function parseCashDenominations(
  input: DenominationCounts,
): CashDenominations | null {
  const n500 = parseWholeCount(input.n500);
  const n200 = parseWholeCount(input.n200);
  const n100 = parseWholeCount(input.n100);
  const n50 = parseWholeCount(input.n50);
  const n20 = parseWholeCount(input.n20);
  const n10 = parseWholeCount(input.n10);
  const coinsTrimmed = input.coins.trim();
  const coinsPaise = coinsTrimmed === "" ? 0 : rupeesToPaise(coinsTrimmed);

  if (
    n500 === null ||
    n200 === null ||
    n100 === null ||
    n50 === null ||
    n20 === null ||
    n10 === null ||
    coinsPaise === null ||
    coinsPaise < 0
  ) {
    return null;
  }

  return { n500, n200, n100, n50, n20, n10, coinsPaise };
}

export function sumDenominationsPaise(
  denominations: CashDenominations,
): number {
  return (
    denominations.n500 * 50_000 +
    denominations.n200 * 20_000 +
    denominations.n100 * 10_000 +
    denominations.n50 * 5_000 +
    denominations.n20 * 2_000 +
    denominations.n10 * 1_000 +
    denominations.coinsPaise
  );
}
