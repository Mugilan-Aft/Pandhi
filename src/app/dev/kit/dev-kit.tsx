"use client";

import { Avatar } from "@astryxdesign/core/Avatar";
import { Badge } from "@astryxdesign/core/Badge";
import { Heading } from "@astryxdesign/core/Heading";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { Theme } from "@astryxdesign/core/theme";
import { useState } from "react";

import { CategoryCard } from "@/components/staff/category-card";
import { DataTable } from "@/components/staff/data-table";
import { IconButton } from "@/components/staff/icon-button";
import { MenuItemCard } from "@/components/staff/menu-item-card";
import { AppIcon } from "@/components/icons/app-icon";
import { PillButton } from "@/components/staff/pill-button";
import { PrimaryAction } from "@/components/staff/primary-action";
import { SectionCard } from "@/components/staff/section-card";
import { ChoiceButtons } from "@/components/staff/choice-buttons";
import { StatCard } from "@/components/staff/stat-card";
import { StatusPill } from "@/components/staff/status-pill";
import { restaurantBrand, restaurantTheme } from "@/themes/restaurant";

const rows = [
  {
    id: "filter-coffee",
    name: "Filter coffee",
    detail: "Hot drinks",
    status: "available" as const,
  },
  {
    id: "masala-dosa",
    name: "Masala dosa",
    detail: "Tiffin",
    status: "restock" as const,
  },
  {
    id: "lime-soda",
    name: "Lime soda",
    detail: "Cold drinks",
    status: "unavailable" as const,
  },
];

function KitSection({ mode }: { mode: "light" | "dark" }) {
  const [tab, setTab] = useState("orders");
  const [query, setQuery] = useState("");
  const [actionNote, setActionNote] = useState("Ready");

  return (
    <Theme theme={restaurantTheme} mode={mode}>
      <SectionCard title={mode === "light" ? "Light" : "Dark"}>
        <HStack gap={3} vAlign="center">
          <Avatar
            name="Annamithra"
            src={restaurantBrand.logo}
            alt="Annamithra"
            size={48}
          />
          <VStack gap={0}>
            <Text>Thursday, 26 November</Text>
            <Text>Total: 12 orders</Text>
          </VStack>
        </HStack>
        <TextInput
          label="Search"
          type="search"
          value={query}
          onChange={setQuery}
          placeholder="Ctrl K"
          startIcon="search"
          width="100%"
        />
        <HStack gap={2} vAlign="center">
          <PillButton label="Report" />
          <IconButton
            label="Notifications, 2 unread"
            icon={<AppIcon name="notifications" />}
          />
          <Text>2 unread</Text>
        </HStack>
        <ChoiceButtons
          label="Service"
          value={tab}
          onChange={setTab}
          options={[
            { value: "orders", label: "Orders" },
            { value: "menu", label: "Menu" },
            {
              value: "reports",
              label: "Reports",
              isDisabled: true,
              disabledReason: "Reports open after the shift is closed",
            },
          ]}
        />
        <Text>{tab === "orders" ? "Open orders" : "Menu items"}</Text>
        <HStack gap={3}>
          <StatCard label="Open bills" value="4" hint="Still on the floor" />
          <StatCard label="Settled" value="8" hint="Paid today" />
        </HStack>
        <HStack gap={2} vAlign="center">
          <StatusPill status="available" />
          <StatusPill status="restock" />
          <StatusPill status="unavailable" />
          <StatusPill status="free" />
          <StatusPill status="occupied" />
        </HStack>
        <HStack gap={3} vAlign="stretch">
          <CategoryCard
            name="Coffee"
            count={12}
            tone={0}
            isSelected
            needsRestock={false}
            onSelect={() => undefined}
          />
          <CategoryCard
            name="Tea"
            count={12}
            tone={1}
            isSelected
            needsRestock={false}
            onSelect={() => undefined}
          />
          <CategoryCard
            name="Snack"
            count={12}
            tone={2}
            isSelected
            needsRestock
            onSelect={() => undefined}
          />
        </HStack>
        <HStack gap={3}>
          <MenuItemCard
            index={0}
            name="Espresso"
            imageUrl={null}
            priceLabel="₹4.20"
            available
            density="photo"
            onAdd={() => undefined}
          />
          <MenuItemCard
            index={1}
            name="Earl Grey"
            imageUrl={null}
            priceLabel="₹4.50"
            available={false}
            density="photo"
            onAdd={() => undefined}
          />
        </HStack>
        <DataTable rows={rows} />
        <PrimaryAction
          label="New order"
          onClick={() => setActionNote("New order")}
        />
        <Text>{actionNote}</Text>
        <HStack gap={2} vAlign="center">
          <Badge label="Chart yellow" variant="yellow" />
          <Badge label="Gauge lime" variant="green" />
          <Badge label="Salmon" variant="orange" />
        </HStack>
      </SectionCard>
    </Theme>
  );
}

const kitFonts = {
  jakarta: "var(--font-jakarta)",
  manrope: "var(--font-manrope)",
  sora: "var(--font-sora)",
  figtree: "var(--font-figtree)",
} as const;

export function DevKit({ font = "jakarta" }: { font?: string }) {
  const chosen = font in kitFonts ? (font as keyof typeof kitFonts) : "jakarta";
  return (
    <VStack
      gap={6}
      padding={6}
      style={
        chosen === "jakarta"
          ? undefined
          : { ["--font-jakarta" as string]: kitFonts[chosen] }
      }
    >
      <Heading level={1}>Component kit</Heading>
      <Text>
        Light and dark use the restaurant theme. The mark is this
        restaurant&apos;s logo. Font is {chosen}. Switch with ?font=manrope,
        ?font=sora, or ?font=figtree.
      </Text>
      <KitSection mode="light" />
      <KitSection mode="dark" />
    </VStack>
  );
}
