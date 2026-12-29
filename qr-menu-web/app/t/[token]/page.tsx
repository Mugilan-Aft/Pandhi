import { redirect } from "next/navigation";

import { tableCodeFromToken } from "@/lib/public-menu";

export const dynamic = "force-dynamic";

export default async function TokenMenuPage({
  params,
}: {
  params: Promise<{ token: string }>;
}) {
  const { token } = await params;
  const tableCode = await tableCodeFromToken(token);
  if (!tableCode) {
    return (
      <main className="center-page">
        <div className="panel">
          <h1>This QR is not for ordering</h1>
          <p className="scan-line">Please ask staff.</p>
        </div>
      </main>
    );
  }
  redirect(`/menu/${encodeURIComponent(tableCode)}?token=${encodeURIComponent(token)}`);
}
