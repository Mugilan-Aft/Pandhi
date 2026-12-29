import { Suspense } from "react";
import { connection } from "next/server";

import { LoginForm } from "@/app/(auth)/login/login-form";
import { rememberedShop } from "@/lib/restaurant/shop-brand";
import { PageLoader } from "@/components/staff/page-loader";

export default function LoginPage({
  searchParams,
}: {
  searchParams: Promise<{ reason?: string }>;
}) {
  return (
    <Suspense fallback={<PageLoader variant="screen" hasLogo />}>
      <LoginSession searchParams={searchParams} />
    </Suspense>
  );
}

async function LoginSession({
  searchParams,
}: {
  searchParams: Promise<{ reason?: string }>;
}) {
  await connection();
  const [query, shop] = await Promise.all([searchParams, rememberedShop()]);

  return <LoginForm reason={query.reason ?? null} shop={shop} />;
}
