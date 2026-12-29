/**
 * Staff see three table states: Free, Occupied and Bill requested.
 * Reservations were removed from the staff UI; a table the database still
 * marks reserved (until its booking expires) is shown, and seated, as free.
 */
export type VisibleTableStatus = "free" | "occupied" | "bill_requested";

export function visibleTableStatus(
  status: "free" | "occupied" | "bill_requested" | "reserved",
): VisibleTableStatus {
  return status === "reserved" ? "free" : status;
}
