import "server-only";

import { createAdminClient } from "@/lib/db/admin";

/** `menu` is public; `wastage` and `expense-attachments` are private. */
export type StorageBucket = "menu" | "wastage" | "expense-attachments";

/**
 * Stores an object in Supabase Storage. Callers check the staff role first
 * and build the key from the session's restaurant id.
 */
export async function putObject(input: {
  bucket: StorageBucket;
  key: string;
  body: Uint8Array;
  contentType: string;
  overwrite: boolean;
}): Promise<{ error: string | null }> {
  try {
    const admin = createAdminClient();
    const { error } = await admin.storage
      .from(input.bucket)
      .upload(input.key, input.body, {
        contentType: input.contentType,
        upsert: input.overwrite,
        ...(input.bucket === "menu" ? { cacheControl: "31536000" } : {}),
      });
    return { error: error ? error.message : null };
  } catch (error) {
    return { error: error instanceof Error ? error.message : "Upload failed." };
  }
}

/** Removes an object from Supabase Storage. */
export async function deleteObject(input: {
  bucket: StorageBucket;
  key: string;
}): Promise<{ error: string | null }> {
  try {
    const admin = createAdminClient();
    const { error } = await admin.storage
      .from(input.bucket)
      .remove([input.key]);
    return { error: error ? error.message : null };
  } catch (error) {
    return { error: error instanceof Error ? error.message : "Delete failed." };
  }
}
