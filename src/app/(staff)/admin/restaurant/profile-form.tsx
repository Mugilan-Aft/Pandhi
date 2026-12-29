"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { Grid } from "@astryxdesign/core/Grid";
import { Switch } from "@astryxdesign/core/Switch";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import { TextArea } from "@astryxdesign/core/TextArea";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useState, useTransition } from "react";

import { SectionCard } from "@/components/staff/section-card";
import { saveRestaurantProfile } from "@/lib/restaurant/actions";
import {
  profileFieldErrors,
  type RestaurantProfileField,
  type RestaurantProfileInput,
} from "@/lib/restaurant/schema";

type TextField = Exclude<RestaurantProfileField, "printLogo">;

/** Shown under an empty optional field. Nothing prints for it. */
const NOT_SET = "Not set. Left off the bill until you fill it in.";

export function RestaurantProfileForm({
  initial,
  currency,
  timeZone,
}: {
  initial: RestaurantProfileInput;
  currency: string;
  timeZone: string;
}) {
  const [profile, setProfile] = useState<RestaurantProfileInput>(initial);
  const [touched, setTouched] = useState(false);
  const [result, setResult] = useState<{
    status: "success" | "error";
    message: string;
  } | null>(null);
  const [isSaving, startSaving] = useTransition();
  const errors = touched ? profileFieldErrors(profile) : {};

  function field(name: TextField, help?: string) {
    const message = errors[name];
    const isEmpty = (profile[name] ?? "").trim() === "";
    return {
      value: profile[name],
      onChange: (value: string) => {
        setProfile((current) => ({ ...current, [name]: value }));
        setResult(null);
      },
      description: isEmpty && name !== "name" ? NOT_SET : help,
      status: message ? { type: "error" as const, message } : undefined,
      autoComplete: "off",
    };
  }

  function save() {
    setTouched(true);
    if (Object.keys(profileFieldErrors(profile)).length > 0) {
      setResult({
        status: "error",
        message: "Not saved. Fix the fields marked below.",
      });
      return;
    }
    startSaving(async () => {
      const saved = await saveRestaurantProfile(profile);
      if (saved.error || !saved.profile) {
        setResult({
          status: "error",
          message: saved.error ?? "The settings were not saved.",
        });
        return;
      }
      setProfile(saved.profile);
      setTouched(false);
      setResult({
        status: "success",
        message: "Saved. The header and new bills use these details.",
      });
    });
  }

  return (
    <VStack gap={4} className="settings-page">
      <Text type="supporting">
        These details appear in the header and on every printed bill. Empty
        fields are left off the bill.
      </Text>
      <Grid columns={{ minWidth: 360, max: 2 }} gap={4}>
        <SectionCard title="Restaurant profile">
          <VStack gap={3}>
            <TextInput
              label="Restaurant name"
              isRequired
              {...field("name", "Shown in the header and at the top of bills.")}
            />
            <TextInput
              label="Legal name"
              isOptional
              {...field(
                "legalName",
                "Printed under the name only when it is different.",
              )}
            />
          </VStack>
        </SectionCard>

        <SectionCard title="Legal and tax">
          <VStack gap={3}>
            <TextInput
              label="GSTIN"
              isOptional
              {...field("gstin", "15 characters, for example 33AABCU9603R1ZX.")}
            />
            <TextInput
              label="FSSAI licence number"
              inputMode="numeric"
              isOptional
              {...field("fssai", "14 digits.")}
            />
          </VStack>
        </SectionCard>

        <SectionCard title="Contact and address">
          <VStack gap={3}>
            <TextArea
              label="Address"
              rows={3}
              isOptional
              {...field("address")}
            />
            <TextInput
              label="Phone number"
              type="tel"
              inputMode="tel"
              isOptional
              {...field("phone", "10-digit mobile number. +91 is optional.")}
            />
          </VStack>
        </SectionCard>

        <SectionCard title="Bill and receipt">
          <VStack gap={3}>
            <TextArea
              label="Thank-you note"
              rows={2}
              isOptional
              {...field(
                "billFooter",
                'Printed at the end of the bill. Empty prints "Thank you! Visit again."',
              )}
            />
            <Switch
              label="Print logo on bill"
              description="Off by default. Thermal printers print a logo slowly, in black and white."
              value={profile.printLogo ?? false}
              onChange={(on) => {
                setProfile((current) => ({ ...current, printLogo: on }));
                setResult(null);
              }}
            />
            <Grid columns={{ minWidth: 160, max: 2 }} gap={3}>
              <TextInput
                label="Currency"
                value={currency}
                onChange={() => {}}
                isReadOnly
                description="Set when the restaurant was created."
              />
              <TextInput
                label="Time zone"
                value={timeZone}
                onChange={() => {}}
                isReadOnly
                description="Business days end at midnight here."
              />
            </Grid>
          </VStack>
        </SectionCard>
      </Grid>

      {result ? (
        <Banner
          status={result.status}
          title={result.status === "success" ? "Saved" : result.message}
          description={result.status === "success" ? result.message : undefined}
          collapsible={false}
        />
      ) : null}
      <HStack gap={2}>
        <Button
          label={isSaving ? "Saving…" : "Save profile"}
          variant="primary"
          isDisabled={isSaving}
          onClick={save}
        />
      </HStack>
    </VStack>
  );
}
