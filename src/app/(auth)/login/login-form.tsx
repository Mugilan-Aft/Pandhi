"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { HStack, VStack } from "@astryxdesign/core/Layout";
import { Link } from "@astryxdesign/core/Link";
import { Heading, Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import {
  useEffect,
  useRef,
  useState,
  useTransition,
  type KeyboardEvent,
} from "react";

import { PosLogo } from "@/components/staff/pos-logo";
import { ShopLogo } from "@/components/staff/shop-logo";
import { signIn } from "@/lib/auth/actions";
import { PRODUCT_CREDIT } from "@/lib/brand";

export function LoginForm({
  reason = null,
  shop = null,
}: {
  reason?: string | null;
  /** This computer's shop, remembered from the last sign-in. */
  shop?: { name: string; logoUrl: string | null } | null;
}) {
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [isSigningIn, startSignIn] = useTransition();
  const emailRef = useRef<HTMLInputElement>(null);
  const passwordRef = useRef<HTMLInputElement>(null);

  // Focus the email field on mount without pre-filling credentials.
  useEffect(() => {
    const frame = requestAnimationFrame(() => {
      emailRef.current?.focus();
    });
    return () => cancelAnimationFrame(frame);
  }, []);

  function submit() {
    if (isSigningIn) {
      return;
    }
    setError(null);
    startSignIn(async () => {
      const result = await signIn({ email: email.trim(), password });
      if (result?.error) {
        setError(result.error);
        setPassword("");
        passwordRef.current?.focus();
      }
    });
  }

  function onKeyDown(event: KeyboardEvent<HTMLElement>) {
    if (event.key === "Enter") {
      event.preventDefault();
      submit();
    }
  }

  return (
    <main className="login-shell">
      <VStack gap={4} className="login-container">
        <div className="login-card">
          <VStack gap={4}>
            <VStack gap={2} className="login-header">
              <HStack gap={4} vAlign="center" className="login-brand-row">
                <PosLogo size={48} />
                <VStack gap={1}>
                  <Heading level={1} className="login-title">
                    {shop?.name && shop.name !== "Amudhen"
                      ? shop.name
                      : "அமுதேன்"}
                  </Heading>
                  <Text type="supporting" className="login-subtitle">
                    Pandhi Point of Sale
                  </Text>
                </VStack>
                {shop ? (
                  <div className="login-shop-badge">
                    <ShopLogo name={shop.name} logo={shop.logoUrl} size={32} />
                  </div>
                ) : null}
              </HStack>
            </VStack>

            {reason === "expired" ? (
              <Banner
                status="warning"
                title="Your session expired. Sign in again."
                collapsible={false}
              />
            ) : null}

            <VStack gap={3} className="login-fields">
              <TextInput
                ref={emailRef}
                label="Email"
                type="email"
                size="lg"
                placeholder="Enter your email"
                value={email}
                onChange={setEmail}
                onKeyDown={onKeyDown}
                autoComplete="new-password"
              />
              <TextInput
                ref={passwordRef}
                label="Password"
                type="password"
                size="lg"
                placeholder="Enter your password"
                value={password}
                onChange={setPassword}
                onKeyDown={onKeyDown}
                autoComplete="new-password"
                status={error ? { type: "error", message: error } : undefined}
              />
              <Button
                label="Sign in"
                variant="primary"
                size="lg"
                className="login-submit"
                isLoading={isSigningIn}
                onClick={submit}
              />
            </VStack>
          </VStack>
        </div>

        {process.env.NEXT_PUBLIC_DATA_API_PROXY === "1" ? (
          <Link href="/connection">
            Cannot sign in? Check this PC&apos;s connection
          </Link>
        ) : null}
        {PRODUCT_CREDIT ? (
          <Text type="supporting" className="login-credit">
            {PRODUCT_CREDIT}
          </Text>
        ) : null}
      </VStack>
    </main>
  );
}
