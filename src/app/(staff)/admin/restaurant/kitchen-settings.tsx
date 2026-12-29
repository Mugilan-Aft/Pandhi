"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Switch } from "@astryxdesign/core/Switch";
import { useState, useTransition } from "react";

import { SectionCard } from "@/components/staff/section-card";
import { saveKitchenSettings } from "@/lib/restaurant/actions";
import type { KitchenSettings } from "@/lib/restaurant/schema";

/** Settings > Kitchen: printed kitchen slips. */
export function KitchenSettingsCard({ initial }: { initial: KitchenSettings }) {
  const [settings, setSettings] = useState<KitchenSettings>(initial);
  const [result, setResult] = useState<{
    status: "success" | "error";
    message: string;
  } | null>(null);
  const [isSaving, startSaving] = useTransition();

  function change(next: Partial<KitchenSettings>) {
    setSettings((current) => ({ ...current, ...next }));
    setResult(null);
  }

  function save() {
    startSaving(async () => {
      const saved = await saveKitchenSettings(settings);
      if (saved.error || !saved.settings) {
        setResult({
          status: "error",
          message: saved.error ?? "The kitchen settings were not saved.",
        });
        return;
      }
      setSettings(saved.settings);
      setResult({ status: "success", message: "Kitchen settings saved." });
    });
  }

  return (
    <SectionCard title="Kitchen">
      <VStack gap={3}>
        <Switch
          label="Print kitchen slips with the bill"
          description="Master on/off. When on, every takeaway, AC and Non-AC order prints one 80 mm KOT per station, from a QR or from the counter."
          value={settings.printCounterKot}
          onChange={(on) => change({ printCounterKot: on })}
        />
        {result ? (
          <Banner
            status={result.status}
            title={result.message}
            collapsible={false}
          />
        ) : null}
        <HStack gap={2}>
          <Button
            label={isSaving ? "Saving…" : "Save kitchen settings"}
            variant="primary"
            isDisabled={isSaving}
            onClick={save}
          />
        </HStack>
      </VStack>
    </SectionCard>
  );
}
