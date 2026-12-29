import { notFound } from "next/navigation";

import { DevKit } from "@/app/dev/kit/dev-kit";

export default async function DevKitPage({
  searchParams,
}: {
  searchParams: Promise<{ font?: string }>;
}) {
  if (process.env.NODE_ENV === "production") {
    notFound();
  }
  const { font } = await searchParams;

  return <DevKit font={font} />;
}
