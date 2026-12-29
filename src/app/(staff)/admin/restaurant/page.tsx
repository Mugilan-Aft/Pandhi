import { Suspense } from "react";
import { connection } from "next/server";
import { Banner } from "@astryxdesign/core/Banner";

import { VStack } from "@astryxdesign/core/Stack";

import { KitchenPrinterSettings } from "@/app/(staff)/admin/restaurant/kitchen-printer-settings";
import { KitchenSettingsCard } from "@/app/(staff)/admin/restaurant/kitchen-settings";
import { PrinterSettingsCard } from "@/app/(staff)/admin/restaurant/printer-settings";
import { RestaurantProfileForm } from "@/app/(staff)/admin/restaurant/profile-form";
import { RevisionSettingsCard } from "@/app/(staff)/admin/restaurant/revision-settings";
import { ShopLogoCard } from "@/app/(staff)/admin/restaurant/shop-logo-card";
import { logoUrl } from "@/lib/restaurant/logo";
import { requireStaff } from "@/lib/auth/dal";
import { ROUTE_ACCESS } from "@/lib/auth/nav";
import { ownerAreaIsOpen } from "@/lib/auth/owner-area";
import { OwnerArea, OwnerUnlock } from "@/components/staff/owner-area";
import { createClient } from "@/lib/db/server";
import { loadBillPrinterSettings } from "@/lib/pos/printer-actions";
import { ConnectionReport } from "@/components/connection-report";
import { dataProxyEnabled } from "@/lib/db/data-proxy";
import { PageLoader } from "@/components/staff/page-loader";

export default function RestaurantProfilePage() {
  return (
    <Suspense fallback={<PageLoader variant="content" />}>
      <RestaurantProfileContent />
    </Suspense>
  );
}

async function RestaurantProfileContent() {
  await connection();
  const staff = await requireStaff(
    ROUTE_ACCESS["/admin/restaurant"],
    "/admin/restaurant",
  );
  if (!(await ownerAreaIsOpen(staff.userId))) {
    return <OwnerUnlock />;
  }
  const db = await createClient();
  const { data, error } = await db
    .from("restaurants")
    .select(
      "name, legal_name, address, phone, gstin, fssai_no, bill_footer, currency, timezone, logo_path, print_logo, receipt_cols, print_counter_kot, revise_needs_approval, revision_flag_after",
    )
    .eq("id", staff.restaurantId)
    .maybeSingle();
  if (error || !data) {
    return (
      <Banner
        status="error"
        title={error?.message ?? "The restaurant profile could not be read."}
        collapsible={false}
      />
    );
  }
  const printers = await loadBillPrinterSettings();
  return (
    <OwnerArea>
      <VStack gap={4}>
        <ShopLogoCard
          restaurantName={data.name}
          logoUrl={logoUrl(data.logo_path)}
        />
        <RestaurantProfileForm
          initial={{
            name: data.name,
            legalName: data.legal_name ?? "",
            address: data.address ?? "",
            phone: data.phone ?? "",
            gstin: data.gstin ?? "",
            fssai: data.fssai_no ?? "",
            billFooter: data.bill_footer ?? "",
            printLogo: data.print_logo,
          }}
          currency={data.currency}
          timeZone={data.timezone}
        />
        <PrinterSettingsCard
          initial={{ receiptCols: data.receipt_cols ?? 48 }}
          printers={printers}
        />
        {printers.canChoose ? (
          <KitchenPrinterSettings printers={printers} />
        ) : null}
        {dataProxyEnabled() ? <ConnectionReport /> : null}
        <KitchenSettingsCard
          initial={{
            printCounterKot: data.print_counter_kot,
          }}
        />
        <RevisionSettingsCard
          initial={{
            everyNeedsApproval: data.revise_needs_approval,
            flagAfter: data.revision_flag_after,
          }}
        />
      </VStack>
    </OwnerArea>
  );
}
