import { z } from "zod";

const money = z.number().int();

export const customerCardSchema = z
  .object({
    id: z.uuid(),
    name: z.string(),
    phone: z.string().nullable(),
    birthday: z.string().nullable(),
    anniversary: z.string().nullable(),
    serviceMessages: z.boolean(),
    serviceConsentAt: z.string().nullable(),
    serviceConsentMethod: z.string().nullable(),
    marketing: z.boolean(),
    marketingConsentAt: z.string().nullable(),
    marketingConsentMethod: z.string().nullable(),
    notes: z.string().nullable(),
    visitCount: z.number().int().nonnegative(),
    lifetimeSpendPaise: money.nonnegative(),
    lastVisitOn: z.string().nullable(),
    points: z.number().int(),
    pointsValuePaise: money.nonnegative(),
    tierName: z.string().nullable(),
    phoneVerified: z.boolean(),
    deleted: z.boolean(),
  })
  .strict();

export type CustomerCard = z.infer<typeof customerCardSchema>;

const tierSchema = z
  .object({
    id: z.uuid(),
    name: z.string(),
    rank: z.number().int(),
    percent: z.number().int(),
    percentBp: z.number().int(),
    capPaise: money.nullable(),
    perks: z.string().nullable(),
    minLifetimeSpendPaise: money.nullable(),
    validityDays: z.number().int().nullable(),
    active: z.boolean(),
  })
  .strict();

const programSchema = z
  .object({
    earnSpendPaise: money.positive(),
    redeemValuePaise: money.positive(),
    expiryDays: z.number().int().nullable(),
    active: z.boolean(),
  })
  .strict();

export const customerDirectorySchema = z
  .object({
    program: programSchema.nullable(),
    tiers: z.array(tierSchema),
    customers: z.array(customerCardSchema),
  })
  .strict();

export type CustomerDirectory = z.infer<typeof customerDirectorySchema>;
export type MembershipTier = z.infer<typeof tierSchema>;

export const customerProfileSchema = z
  .object({
    customerId: z.uuid(),
    name: z.string().trim().min(1).max(80),
    phone: z.string().trim().min(8).max(20),
    birthday: z.string().trim().max(10),
    anniversary: z.string().trim().max(10),
    serviceMessages: z.boolean(),
    marketing: z.boolean(),
    notes: z.string().trim().max(500),
  })
  .strict();

export const loyaltyProgramSchema = z
  .object({
    earnSpendPaise: z.number().int().positive(),
    redeemValuePaise: z.number().int().positive(),
    expiryDays: z.number().int().min(1).max(3650).nullable(),
    active: z.boolean(),
  })
  .strict();

export const membershipTierSchema = z
  .object({
    tierId: z.uuid().nullable(),
    name: z.string().trim().min(1).max(40),
    rank: z.number().int().min(1).max(100),
    percent: z.number().int().min(0).max(100),
    capPaise: z.number().int().nonnegative(),
    perks: z.string().trim().max(200),
    minLifetimeSpendPaise: z.number().int().nonnegative().nullable(),
    validityDays: z.number().int().min(1).max(3650).nullable(),
    active: z.boolean(),
  })
  .strict();

export const enrolCustomerSchema = z
  .object({
    customerId: z.uuid(),
    tierId: z.uuid(),
    validFrom: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
    validUntil: z
      .string()
      .regex(/^\d{4}-\d{2}-\d{2}$/)
      .nullable(),
  })
  .strict();

export const adjustLoyaltyPointsSchema = z
  .object({
    customerId: z.uuid(),
    points: z.number().int().min(-1000000).max(1000000),
    reason: z.string().trim().min(1).max(200),
  })
  .strict();

export const deleteCustomerDataSchema = z
  .object({
    customerId: z.uuid(),
    phone: z.string().trim().min(8).max(20),
  })
  .strict();

export const searchCustomersSchema = z
  .object({
    query: z.string().trim().max(80),
  })
  .strict();

export const createCustomerSchema = z
  .object({
    name: z.string().trim().min(1).max(80),
    phone: z.string().trim().min(10).max(20),
  })
  .strict();

export const mergeCustomersSchema = z
  .object({
    sourceId: z.uuid(),
    targetId: z.uuid(),
  })
  .strict();

export const deleteMistakenCustomerSchema = z
  .object({
    customerId: z.uuid(),
  })
  .strict();

/** Normalizes a phone string into a 10-digit Indian mobile number (6-9 start), or null if invalid. */
export function normalizeIndianMobile(input: string): string | null {
  const digits = input.replace(/\D/g, "");
  return /^[6-9]\d{9}$/.test(digits) ? digits : null;
}

/**
 * Pre-fills "new customer" from what the cashier searched for: digits go to
 * the phone field, anything else to the name.
 */
export function newCustomerPrefill(query: string): {
  name: string;
  phone: string;
} {
  const trimmed = query.trim();
  const digits = trimmed.replace(/\D/g, "");
  return digits ? { name: "", phone: digits } : { name: trimmed, phone: "" };
}

/** Formats the compact single-line summary shown in the POS cart panel. */
export function formatCompactCustomerLine(
  customer: Pick<CustomerCard, "name" | "phone" | "tierName" | "points">,
): string {
  return [
    customer.name,
    customer.phone ?? "No phone",
    customer.tierName,
    `${customer.points.toLocaleString("en-IN")} pts`,
  ]
    .filter((part): part is string => Boolean(part && part.trim().length > 0))
    .join(" · ");
}

export const confirmCustomerCodeSchema = z
  .object({
    customerId: z.uuid(),
    code: z.string().regex(/^\d{6}$/),
  })
  .strict();

export const issuedCodeSchema = z
  .object({
    code: z.string().regex(/^\d{6}$/),
    phone: z.string().min(8).max(15),
    restaurantId: z.uuid(),
  })
  .strict();

export function readCustomerCard(value: unknown): CustomerCard | null {
  const parsed = customerCardSchema.safeParse(value);
  return parsed.success ? parsed.data : null;
}

export function readCustomerDirectory(
  value: unknown,
): CustomerDirectory | null {
  const parsed = customerDirectorySchema.safeParse(value);
  return parsed.success ? parsed.data : null;
}

export function consentLabel(method: string | null) {
  if (method === "staff_register") {
    return "Told a staff member";
  }
  if (method === "customer_link") {
    return "Customer link";
  }
  if (method === "import") {
    return "Imported";
  }
  if (method === "paper") {
    return "Paper form";
  }
  return "Not recorded";
}

/**
 * The walk-in guests the seed creates for each restaurant. They are kept in
 * the data (bills point at them) but are not people to look after, so the
 * Customers list leaves them out.
 */
export const SYSTEM_CUSTOMER_PHONES: readonly string[] = [
  "9000000001",
  "9000000002",
];

export function isSystemCustomer(person: Pick<CustomerCard, "phone">) {
  return person.phone !== null && SYSTEM_CUSTOMER_PHONES.includes(person.phone);
}

/** Real customers whose name or phone contains the query, in list order. */
export function filterCustomers<T extends Pick<CustomerCard, "name" | "phone">>(
  customers: readonly T[],
  query: string,
): T[] {
  const needle = query.trim().toLowerCase();
  const digits = needle.replace(/\D/g, "");
  return customers.filter(
    (person) =>
      !isSystemCustomer(person) &&
      (needle === "" ||
        person.name.toLowerCase().includes(needle) ||
        (digits !== "" && (person.phone ?? "").includes(digits))),
  );
}

/**
 * What a guest gets back, in basis points of spend: one point is earned per
 * `earnSpendPaise` and pays `redeemValuePaise`. Rs 1 earn and Rs 1 redeem is
 * 10000 (100%).
 */
export function cashbackBasisPoints(program: {
  earnSpendPaise: number;
  redeemValuePaise: number;
}): number {
  return Math.round(
    (program.redeemValuePaise * 10000) / program.earnSpendPaise,
  );
}

/** Above this, the Loyalty tab warns that the program gives too much back. */
export const CASHBACK_WARNING_BASIS_POINTS = 2000;

export const pointsEntrySchema = z
  .object({
    id: z.uuid(),
    kind: z.enum(["earn", "redeem", "expire", "adjust"]),
    points: z.number().int(),
    reason: z.string().nullable(),
    businessDate: z.string(),
    billNo: z.string().nullable(),
  })
  .strict();

export type PointsEntry = z.infer<typeof pointsEntrySchema>;
