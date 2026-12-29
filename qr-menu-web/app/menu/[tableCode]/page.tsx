import { MenuScreen } from "@/components/menu-screen";
import { tableNameFromPath } from "@/lib/place";
import { loadPublicMenu } from "@/lib/public-menu";

export const dynamic = "force-dynamic";

export default async function TableMenuPage({
  params,
  searchParams,
}: {
  params: Promise<{ tableCode: string }>;
  searchParams: Promise<{ token?: string }>;
}) {
  const { tableCode } = await params;
  const { token } = await searchParams;
  const result = await loadPublicMenu(
    tableNameFromPath(tableCode),
    token ?? "",
  );
  if (!result.ok) {
    return (
      <main className="center-page">
        <div className="panel">
          <h1>This QR is not for ordering</h1>
          <p className="scan-line">Please ask staff.</p>
        </div>
      </main>
    );
  }
  return <MenuScreen menu={result.menu} token={token ?? ""} />;
}
