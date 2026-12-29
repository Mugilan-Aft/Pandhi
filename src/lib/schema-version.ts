/**
 * The database schema this build needs (docs/desktop-updates.md). Raise it in
 * the same commit as a migration that records a new version in
 * app.schema_version_log; schema-version.test.ts keeps the two in step.
 */
export const REQUIRED_SCHEMA = 1;

export type SchemaCheck =
  /** The database has at least the schema this build needs. */
  | { state: "ok"; live: number; required: number }
  /** The database is older: this build must not run on it. */
  | { state: "pending"; live: number; required: number }
  /** The database could not be asked (offline): say nothing, keep running. */
  | { state: "unknown"; live: null; required: number };

/** What a schema version read from the database means for this build. */
export function checkSchema(
  live: number | null,
  required: number = REQUIRED_SCHEMA,
): SchemaCheck {
  if (live === null || !Number.isInteger(live) || live < 0) {
    return { state: "unknown", live: null, required };
  }
  return live >= required
    ? { state: "ok", live, required }
    : { state: "pending", live, required };
}

/**
 * Whether a release that needs `requiredSchema` may be installed on a till
 * whose database is at `live`. A release without the field needs nothing; an
 * unknown live version blocks any release that needs a schema.
 */
export function releaseFitsDatabase(
  requiredSchema: number | null | undefined,
  live: number | null,
): boolean {
  if (requiredSchema === null || requiredSchema === undefined) {
    return true;
  }
  if (!Number.isInteger(requiredSchema) || requiredSchema < 0) {
    return false;
  }
  if (requiredSchema === 0) {
    return true;
  }
  return live !== null && live >= requiredSchema;
}
