import { Badge } from "@astryxdesign/core/Badge";
import { Icon } from "@astryxdesign/core/Icon";
import type { IconName } from "@astryxdesign/core/Icon";

const statusCopy = {
  available: { label: "Available", variant: "success", icon: "check" },
  restock: { label: "Need to re-stock", variant: "error", icon: "warning" },
  unavailable: { label: "Unavailable", variant: "error", icon: "error" },
  free: { label: "Free", variant: "success", icon: "check" },
  occupied: { label: "Occupied", variant: "error", icon: "clock" },
  bill_requested: { label: "Bill requested", variant: "warning", icon: "info" },
  reserved: { label: "Reserved", variant: "neutral", icon: "clock" },
  new: { label: "New", variant: "info", icon: "clock" },
  preparing: { label: "Preparing", variant: "warning", icon: "clock" },
  ready: { label: "Ready", variant: "success", icon: "success" },
  served: { label: "Served", variant: "neutral", icon: "check" },
} as const satisfies Record<
  string,
  {
    label: string;
    variant: "success" | "error" | "warning" | "neutral" | "info";
    icon: IconName;
  }
>;

export type StaffStatus = keyof typeof statusCopy;
export type StockStatus = "available" | "restock" | "unavailable";

export function statusText(status: StaffStatus) {
  return statusCopy[status].label;
}

export function StatusPill({
  status,
  isOnFill = false,
}: {
  status: StaffStatus;
  isOnFill?: boolean;
}) {
  const copy = statusCopy[status];
  return (
    <Badge
      label={copy.label}
      variant={isOnFill ? "neutral" : copy.variant}
      icon={<Icon icon={copy.icon} size="sm" aria-hidden />}
    />
  );
}

/**
 * A status legend entry: the same pill the tables use (icon, colour and
 * the state name), so the key and the tiles name the same states.
 */
export function StatusLegend({ status }: { status: StaffStatus }) {
  return <StatusPill status={status} />;
}
