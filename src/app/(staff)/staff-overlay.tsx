"use client";

import { useSearchParams } from "next/navigation";

const references = new Set([
  "ref-pos-coffee",
  "ref-pos-tea",
  "ref-pos-snacks",
  "ref-dashboard",
]);

export default function StaffOverlay() {
  const params = useSearchParams();
  const name = params.get("overlay");
  if (!name || !references.has(name)) {
    return null;
  }
  const parsed = Number(params.get("opacity") ?? "0.5");
  const opacity = Number.isFinite(parsed)
    ? Math.min(1, Math.max(0, parsed))
    : 0.5;

  return (
    <img
      className="staff-overlay"
      src={`/dev/reference/${name}`}
      alt=""
      style={{ opacity }}
    />
  );
}
