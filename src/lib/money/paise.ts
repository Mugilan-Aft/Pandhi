declare const paiseBrand: unique symbol;

/** Integer paise. Totals, tax, discounts, and round-off are computed in Postgres. */
export type Paise = bigint & { readonly [paiseBrand]: "Paise" };

export function asPaise(value: bigint): Paise {
  return value as Paise;
}
