import { z } from "zod";

/** 2-digit state code, 10-character PAN, entity number, Z, check character. */
export const GSTIN_PATTERN = /^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/;
/** FSSAI licence and registration numbers are 14 digits. */
export const FSSAI_PATTERN = /^[0-9]{14}$/;
/** An Indian 10-digit mobile, optional +91, after spaces and hyphens go. */
export const MOBILE_PATTERN = /^(\+91)?[6-9][0-9]{9}$/;

const optionalText = (max: number, message: string) =>
  z.string().trim().max(max, message);

/**
 * The details printed on every bill. Postgres checks the same rules again
 * when the owner saves.
 */
export const restaurantProfileSchema = z
  .object({
    name: z
      .string()
      .trim()
      .min(1, "Enter the restaurant name.")
      .max(80, "Keep the name to 80 characters."),
    legalName: optionalText(120, "Keep the legal name to 120 characters."),
    address: optionalText(240, "Keep the address to 240 characters."),
    phone: z
      .string()
      .transform((value) => value.replace(/[\s-]/g, ""))
      .refine(
        (value) => value === "" || MOBILE_PATTERN.test(value),
        "Enter a 10-digit Indian mobile number, such as +91 98765 43210.",
      )
      // Stored as the 10 digits, like Postgres does.
      .transform((value) => value.slice(-10)),
    gstin: z
      .string()
      .transform((value) => value.replace(/\s/g, "").toUpperCase())
      .refine(
        (value) => value === "" || GSTIN_PATTERN.test(value),
        "Enter a valid 15-character GSTIN, such as 33AABCU9603R1ZX.",
      ),
    fssai: z
      .string()
      .transform((value) => value.replace(/\s/g, ""))
      .refine(
        (value) => value === "" || FSSAI_PATTERN.test(value),
        "Enter the 14-digit FSSAI licence number.",
      ),
    billFooter: optionalText(160, "Keep the footer to 160 characters."),
    /** Print the shop logo at the top of each bill. Off by default. */
    printLogo: z.boolean().default(false),
  })
  .strict();

export type RestaurantProfileInput = z.input<typeof restaurantProfileSchema>;
export type RestaurantProfile = z.output<typeof restaurantProfileSchema>;
export type RestaurantProfileField = keyof RestaurantProfileInput;

/** The first message for each field that failed, for showing beside it. */
export function profileFieldErrors(
  input: RestaurantProfileInput,
): Partial<Record<RestaurantProfileField, string>> {
  const result = restaurantProfileSchema.safeParse(input);
  if (result.success) {
    return {};
  }
  const errors: Partial<Record<RestaurantProfileField, string>> = {};
  for (const issue of result.error.issues) {
    const field = issue.path[0];
    if (typeof field === "string" && field in input && !(field in errors)) {
      errors[field as RestaurantProfileField] = issue.message;
    }
  }
  return errors;
}

/** Settings > Kitchen. */
export const kitchenSettingsSchema = z
  .object({
    /** Print a kitchen slip when a counter order is paid. */
    printCounterKot: z.boolean(),
  })
  .strict();

export type KitchenSettings = z.infer<typeof kitchenSettingsSchema>;

/** Settings > Printer: characters that fit on one line of the roll. */
export const printerSettingsSchema = z
  .object({
    receiptCols: z
      .number()
      .int("Enter a whole number.")
      .min(24, "Use at least 24 characters.")
      .max(64, "Use at most 64 characters."),
  })
  .strict();

export type PrinterSettings = z.infer<typeof printerSettingsSchema>;
