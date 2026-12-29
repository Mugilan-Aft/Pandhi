import "server-only";

import {
  DeleteObjectCommand,
  PutObjectCommand,
  S3Client,
} from "@aws-sdk/client-s3";

/** Buckets declared in neon.ts. `menu` is public_read; the rest are private. */
export type StorageBucket = "menu" | "wastage" | "expense-attachments";

let client: S3Client | null = null;

/**
 * Neon Object Storage (S3-compatible). Credentials, endpoint and region come
 * from the standard AWS_* variables `neon deploy` writes; Neon needs
 * path-style addressing. Server-only: the browser never sees these keys.
 */
function s3(): S3Client {
  client ??= new S3Client({ forcePathStyle: true });
  return client;
}

/**
 * Stores an object. Callers check the staff role first and build the key
 * from the session's restaurant id, which is what the old bucket policies
 * enforced. With `overwrite: false` an existing key is never replaced.
 */
export async function putObject(input: {
  bucket: StorageBucket;
  key: string;
  body: Uint8Array;
  contentType: string;
  overwrite: boolean;
}): Promise<{ error: string | null }> {
  try {
    await s3().send(
      new PutObjectCommand({
        Bucket: input.bucket,
        Key: input.key,
        Body: input.body,
        ContentType: input.contentType,
        ...(input.overwrite ? {} : { IfNoneMatch: "*" }),
        ...(input.bucket === "menu"
          ? { CacheControl: "public, max-age=31536000, immutable" }
          : {}),
      }),
    );
    return { error: null };
  } catch (error) {
    return { error: error instanceof Error ? error.message : "Upload failed." };
  }
}

/** Removes an object. Callers check the role and own the key first. */
export async function deleteObject(input: {
  bucket: StorageBucket;
  key: string;
}): Promise<{ error: string | null }> {
  try {
    await s3().send(
      new DeleteObjectCommand({ Bucket: input.bucket, Key: input.key }),
    );
    return { error: null };
  } catch (error) {
    return { error: error instanceof Error ? error.message : "Delete failed." };
  }
}
