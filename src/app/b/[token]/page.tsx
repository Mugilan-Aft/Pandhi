import { Suspense } from "react";
import { Heading, Text } from "@astryxdesign/core/Text";
import { VStack } from "@astryxdesign/core/Stack";
import { connection } from "next/server";

import { SectionCard } from "@/components/staff/section-card";
import { verifyBillLink } from "@/integrations/messaging/bill-link";
import { formatPaise } from "@/lib/money/format";
import { adminRpc } from "@/lib/db/admin";
import { PageLoader } from "@/components/staff/page-loader";

export default function PublicBillPage({
  params,
  searchParams,
}: {
  params: Promise<{ token: string }>;
  searchParams: Promise<{ exp?: string; sig?: string }>;
}) {
  return (
    <Suspense fallback={<PageLoader variant="screen" />}>
      <PublicBillContent params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function PublicBillContent({
  params,
  searchParams,
}: {
  params: Promise<{ token: string }>;
  searchParams: Promise<{ exp?: string; sig?: string }>;
}) {
  await connection();
  const [{ token }, query] = await Promise.all([params, searchParams]);
  const secret = process.env.BILL_LINK_SECRET;
  if (
    !secret ||
    !query.exp ||
    !query.sig ||
    !verifyBillLink(token, query.exp, query.sig, secret)
  ) {
    return (
      <VStack gap={2}>
        <Heading level={1}>Bill</Heading>
        <SectionCard title="Link">
          <Text>This bill link is not valid.</Text>
        </SectionCard>
      </VStack>
    );
  }
  const loaded = await adminRpc("public_bill", {
    p_token: token,
  });
  const bill = loaded.data;
  if (
    loaded.error ||
    !bill ||
    typeof bill !== "object" ||
    !("billNo" in bill) ||
    typeof bill.billNo !== "string" ||
    !("totalPaise" in bill) ||
    typeof bill.totalPaise !== "number"
  ) {
    return (
      <VStack gap={2}>
        <Heading level={1}>Bill</Heading>
        <SectionCard title="Link">
          <Text>This bill link is not valid.</Text>
        </SectionCard>
      </VStack>
    );
  }
  const lines = Array.isArray(bill.lines) ? bill.lines : [];
  return (
    <VStack gap={2}>
      <Heading level={1}>
        {"restaurant" in bill && typeof bill.restaurant === "string"
          ? bill.restaurant
          : "Bill"}
      </Heading>
      <SectionCard title="Bill">
        <Text>
          {bill.billNo}
          {"businessDate" in bill && typeof bill.businessDate === "string"
            ? `, ${bill.businessDate}`
            : ""}
        </Text>
        {lines.map((line: unknown, index: number) => {
          if (!line || typeof line !== "object") {
            return null;
          }
          const name =
            "name" in line && typeof line.name === "string"
              ? line.name
              : "Item";
          const qty =
            "qty" in line && typeof line.qty === "number" ? line.qty : 1;
          const total =
            "lineTotalPaise" in line && typeof line.lineTotalPaise === "number"
              ? line.lineTotalPaise
              : 0;
          return (
            <Text key={`${name}-${index}`}>
              {qty} × {name}, {formatPaise(total)}
            </Text>
          );
        })}
        <Text>Total {formatPaise(bill.totalPaise)}</Text>
      </SectionCard>
    </VStack>
  );
}
