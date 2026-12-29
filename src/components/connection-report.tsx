"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { List, ListItem } from "@astryxdesign/core/List";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { useCallback, useEffect, useState } from "react";

import { SectionCard } from "@/components/staff/section-card";
import {
  adviceFor,
  reportText,
  resultText,
  ROLE_LABEL,
} from "@/lib/network-report";
import type { NetworkDiagnosis } from "@/lib/network-self-test";

const VERSION = process.env.NEXT_PUBLIC_APP_VERSION ?? "unknown";

/**
 * Settings > Connection, also open from the sign-in screen: a PC with a
 * network problem cannot sign in, so this must not need a session.
 */
export function ConnectionReport() {
  const [diagnosis, setDiagnosis] = useState<NetworkDiagnosis | null>(null);
  const [isTesting, setIsTesting] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);

  const load = useCallback(async (method: "GET" | "POST") => {
    setIsTesting(true);
    setNotice(null);
    try {
      const response = await fetch("/api/network", {
        method,
        cache: "no-store",
      });
      const body = (await response.json()) as {
        diagnosis: NetworkDiagnosis | null;
      };
      setDiagnosis(body.diagnosis);
    } catch {
      setNotice("The test could not run. Close the app and open it again.");
    } finally {
      setIsTesting(false);
    }
  }, []);

  useEffect(() => {
    const timer = window.setTimeout(() => void load("GET"), 0);
    return () => window.clearTimeout(timer);
  }, [load]);

  async function copyReport() {
    try {
      await navigator.clipboard.writeText(reportText(diagnosis, VERSION));
      setNotice("Report copied. It holds no passwords or keys.");
    } catch {
      setNotice("The report could not be copied.");
    }
  }

  return (
    <SectionCard title="Connection">
      <VStack gap={3}>
        {diagnosis ? (
          <Banner
            status={diagnosis.cause === "ok" ? "success" : "error"}
            title={
              diagnosis.cause === "ok" ? "Connected" : "Connection problem"
            }
            description={adviceFor(diagnosis.cause)}
            collapsible={false}
          />
        ) : null}
        {diagnosis ? (
          <List hasDividers density="compact">
            {diagnosis.results.map((result) => (
              <ListItem
                key={result.role}
                label={ROLE_LABEL[result.role]}
                description={`${resultText(result)}${
                  result.code ? `, ${result.code}` : ""
                }`}
              />
            ))}
          </List>
        ) : null}
        {notice ? <Banner status="info" title={notice} /> : null}
        <HStack gap={2} wrap="wrap">
          <Button
            label={isTesting ? "Testing…" : "Test again"}
            variant="primary"
            isLoading={isTesting}
            onClick={() => void load("POST")}
          />
          <Button
            label="Copy report"
            variant="secondary"
            isDisabled={!diagnosis}
            onClick={() => void copyReport()}
          />
        </HStack>
      </VStack>
    </SectionCard>
  );
}
