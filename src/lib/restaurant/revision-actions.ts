"use server";

import { z } from "zod";

import { requireOwnerArea } from "@/lib/auth/owner-area";
import { createClient } from "@/lib/db/server";

/** Settings > Bill revisions (docs/bill-revisions.md). Owner only. */

const revisionSettingsSchema = z
  .object({
    everyNeedsApproval: z.boolean(),
    flagAfter: z.number().int().min(1).max(99),
  })
  .strict();

export type RevisionSettings = z.infer<typeof revisionSettingsSchema>;

export async function saveRevisionSettings(
  input: unknown,
): Promise<{ settings: RevisionSettings | null; error: string | null }> {
  await requireOwnerArea();
  const parsed = revisionSettingsSchema.safeParse(input);
  if (!parsed.success) {
    return { settings: null, error: "Choose a number from 1 to 99." };
  }
  const db = await createClient();
  const { data, error } = await db.schema("app").rpc("save_revision_settings", {
    p_every_needs_approval: parsed.data.everyNeedsApproval,
    p_flag_after: parsed.data.flagAfter,
  });
  if (error) {
    return { settings: null, error: error.message };
  }
  const saved = revisionSettingsSchema.safeParse(data);
  return saved.success
    ? { settings: saved.data, error: null }
    : { settings: null, error: "The settings were not read back." };
}
