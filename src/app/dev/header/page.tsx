import { notFound } from "next/navigation";

import { HeaderPreview } from "@/app/dev/header/header-preview";

/**
 * Dev only: the staff top bar with a chosen name and counts, for layout
 * checks at several widths (e2e/header-layout.spec.ts).
 */
export default async function DevHeaderPage({
  searchParams,
}: {
  searchParams: Promise<{ name?: string; unread?: string; requests?: string }>;
}) {
  if (process.env.NODE_ENV === "production") {
    notFound();
  }
  const query = await searchParams;
  return (
    <HeaderPreview
      staffName={query.name ?? "Owner Test Counter"}
      unread={Number(query.unread ?? 0)}
      requests={Number(query.requests ?? 0)}
    />
  );
}
