"use client";

import { Button } from "@astryxdesign/core/Button";
import { Theme } from "@astryxdesign/core/theme";

import { AccountMenu, StaffTopbar } from "@/app/(staff)/staff-topbar";
import { CountAnchor } from "@/components/staff/count-anchor";
import { IconButton } from "@/components/staff/icon-button";
import { AppIcon } from "@/components/icons/app-icon";
import { StaffSearch } from "@/components/staff/staff-search";
import { restaurantTheme } from "@/themes/restaurant";

export function HeaderPreview({
  staffName,
  unread,
  requests,
}: {
  staffName: string;
  unread: number;
  requests: number;
}) {
  return (
    <Theme theme={restaurantTheme} mode="light">
      <StaffTopbar
        restaurantName="Annamithra"
        logo=""
        heading="Floor & Tables"
        search={
          <StaffSearch
            destinations={[{ href: "/pos", label: "Point of sale" }]}
            pagesOnly
          />
        }
        actions={
          <>
            <CountAnchor count={requests} tone="warning">
              <Button
                label={requests > 0 ? `Requests, ${requests} open` : "Requests"}
                variant="ghost"
                size="lg"
                icon={<AppIcon name="requests" />}
                className="staff-requests-button"
              >
                Requests
              </Button>
            </CountAnchor>
            <CountAnchor count={unread} tone="error">
              <IconButton
                label={
                  unread > 0
                    ? `Notifications, ${unread} unread`
                    : "Notifications, no unread"
                }
                icon={<AppIcon name="notifications" />}
              />
            </CountAnchor>
            <AccountMenu
              staffName={staffName}
              roleName="Owner"
              email="owner@example.test"
              isDark={false}
              isSigningOut={false}
              onSwitchCashier={() => {}}
              onToggleTheme={() => {}}
              onSignOut={() => {}}
            />
          </>
        }
      />
    </Theme>
  );
}
