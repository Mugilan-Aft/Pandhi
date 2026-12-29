"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { NumberInput } from "@astryxdesign/core/NumberInput";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Switch } from "@astryxdesign/core/Switch";
import { Text } from "@astryxdesign/core/Text";
import { useState, useTransition } from "react";

import { SectionCard } from "@/components/staff/section-card";
import {
  saveRevisionSettings,
  type RevisionSettings,
} from "@/lib/restaurant/revision-actions";

/** Settings > Bill revisions: who approves a printed bill's revision. */
export function RevisionSettingsCard({
  initial,
}: {
  initial: RevisionSettings;
}) {
  const [settings, setSettings] = useState(initial);
  const [result, setResult] = useState<{
    status: "success" | "error";
    message: string;
  } | null>(null);
  const [isSaving, startSaving] = useTransition();

  function save() {
    startSaving(async () => {
      const saved = await saveRevisionSettings(settings);
      if (!saved.settings) {
        setResult({
          status: "error",
          message: saved.error ?? "The settings were not saved.",
        });
        return;
      }
      setSettings(saved.settings);
      setResult({ status: "success", message: "Bill revisions saved." });
    });
  }

  return (
    <SectionCard title="Bill revisions">
      <VStack gap={3}>
        <Text>
          A printed bill can be revised before payment under the same number. A
          cashier&apos;s revision that lowers the total waits for an owner or
          manager to approve it under Notifications.
        </Text>
        <Switch
          label="Every revision after printing needs approval"
          description="Off: only revisions that lower the total wait for approval."
          value={settings.everyNeedsApproval}
          onChange={(on) => {
            setSettings((current) => ({ ...current, everyNeedsApproval: on }));
            setResult(null);
          }}
        />
        <NumberInput
          label="Flag bills revised more than"
          description="Times. Reports > Revised bills marks them."
          value={settings.flagAfter}
          min={1}
          max={99}
          isIntegerOnly
          hasNumberSteppers
          onChange={(value) => {
            setSettings((current) => ({ ...current, flagAfter: value }));
            setResult(null);
          }}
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
            label={isSaving ? "Saving…" : "Save bill revisions"}
            variant="primary"
            isDisabled={isSaving}
            onClick={save}
          />
        </HStack>
      </VStack>
    </SectionCard>
  );
}
