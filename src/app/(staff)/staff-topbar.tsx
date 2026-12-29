"use client";

import { Avatar } from "@astryxdesign/core/Avatar";
import { DropdownMenu } from "@astryxdesign/core/DropdownMenu";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";
import type { ReactNode } from "react";

import { ShopLogo } from "@/components/staff/shop-logo";

/**
 * The staff top bar: logo, restaurant name and page title on the left, an
 * optional search, then the action cluster (requests, notifications,
 * account) which never shrinks. The restaurant name and the page title are
 * the same size and weight (18/600); only the page title truncates.
 */
export function StaffTopbar({
  restaurantName,
  logo,
  heading,
  search,
  actions,
}: {
  restaurantName: string;
  logo: string;
  heading: string;
  search?: ReactNode;
  actions: ReactNode;
}) {
  return (
    <HStack gap={3} vAlign="center" hAlign="between" className="staff-topbar">
      <HStack gap={3} vAlign="center" className="staff-brand">
        <ShopLogo name={restaurantName} logo={logo} size={32} />
        <Text weight="semibold" className="staff-brand-name">
          {restaurantName}
        </Text>
        <Heading level={1} className="staff-title">
          {heading}
        </Heading>
      </HStack>
      {search}
      <HStack gap={2} vAlign="center" className="staff-actions">
        {actions}
      </HStack>
    </HStack>
  );
}

/** One round avatar button; the menu shows who is signed in. */
export function AccountMenu({
  staffName,
  roleName,
  email,
  isDark,
  isSigningOut,
  onSwitchCashier,
  onToggleTheme,
  onSignOut,
}: {
  staffName: string;
  roleName: string;
  email: string | null;
  isDark: boolean;
  isSigningOut: boolean;
  onSwitchCashier: () => void;
  onToggleTheme: () => void;
  onSignOut: () => void;
}) {
  return (
    <DropdownMenu
      alignment="end"
      hasChevron={false}
      menuWidth="18rem"
      button={{
        label: `Account, ${staffName}, ${roleName}`,
        isIconOnly: true,
        variant: "ghost",
        size: "lg",
        className: "staff-account-button",
        icon: <Avatar name={staffName} size={36} tooltip={false} alt="" />,
      }}
      header={
        <VStack gap={0} className="staff-account-header">
          <Text weight="semibold" maxLines={1}>
            {staffName}
          </Text>
          <Text type="supporting" color="secondary">
            {roleName}
          </Text>
          {email ? (
            <Text type="supporting" color="secondary" maxLines={1}>
              {email}
            </Text>
          ) : null}
        </VStack>
      }
      items={[
        { label: "Switch cashier", onClick: onSwitchCashier },
        {
          label: isDark ? "Use light theme" : "Use dark theme",
          onClick: onToggleTheme,
        },
        { type: "divider" },
        {
          label: "Sign out",
          variant: "destructive",
          isDisabled: isSigningOut,
          onClick: onSignOut,
        },
      ]}
    />
  );
}
