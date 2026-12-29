"use client";

import { AlertDialog } from "@astryxdesign/core/AlertDialog";
import { Banner } from "@astryxdesign/core/Banner";
import { Selector } from "@astryxdesign/core/Selector";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Theme } from "@astryxdesign/core/theme";
import { usePathname, useRouter } from "next/navigation";
import {
  createContext,
  useContext,
  useEffect,
  useRef,
  useMemo,
  useState,
  useTransition,
  type ReactNode,
} from "react";

import { NotificationCentre } from "@/app/(staff)/notification-centre";
import { ReferenceOverlay } from "@/app/(staff)/reference-overlay";
import { ServiceDesk } from "@/app/(staff)/service-desk";
import { AccountMenu, StaffTopbar } from "@/app/(staff)/staff-topbar";
import { useColorMode } from "@/app/providers";
import { AppIcon } from "@/components/icons/app-icon";
import { DesktopUpdate } from "@/components/staff/desktop-update";
import { IconButton } from "@/components/staff/icon-button";
import { KitchenPrinter } from "@/components/staff/kitchen-printer";
import { PosMenuProvider } from "@/components/staff/pos-menu";
import {
  linksForRole,
  StaffNav,
  StaffSectionTabs,
} from "@/components/staff/staff-nav";
import { StaffSearch } from "@/components/staff/staff-search";
import { selectTerminal, signOut } from "@/lib/auth/actions";
import {
  announceAuthChange,
  AUTH_CHANNEL,
  needsReload,
} from "@/lib/auth/auth-channel";
import { clearClientSessionState } from "@/lib/auth/sign-out-client";
import { openOrderCount } from "@/lib/pos/cart-storage";
import { TILL_PRINTS_KOTS } from "@/lib/pos/kitchen-printer-client";
import type { StaffRole } from "@/lib/auth/nav";
import { FloorLiveProvider, useFloorLive } from "@/lib/floor/connection";
import { restaurantTheme as builtRestaurantTheme } from "@/themes/built/restaurant";
import { restaurantBrand, themeForRestaurant } from "@/themes/restaurant";

const PageTitleContext = createContext<{
  title: string | null;
  setTitle: (title: string | null) => void;
} | null>(null);

export function PageTitle({ title }: { title: string }) {
  const context = useContext(PageTitleContext);
  const setTitle = context?.setTitle;
  useEffect(() => {
    setTitle?.(title);
    return () => setTitle?.(null);
  }, [setTitle, title]);
  return null;
}

function titleFor(pathname: string) {
  const titles: Record<string, string> = {
    "/pos": "Point of sale",
    "/tables": "Tables",
    "/shifts": "Shift",
    "/attendance": "Attendance",
    "/admin": "Settings",
    "/admin/floors": "Floor & Tables",
    "/admin/staff": "Staff",
    "/admin/menu": "Menu",
    "/admin/dashboard": "Dashboard",
    "/admin/reports": "Reports",
    "/admin/reports/bills": "Bulk bills",
    "/admin/customers": "Customers",
    "/admin/inventory": "Inventory",
    "/admin/purchasing": "Purchasing",
    "/admin/expenses": "Expenses",
    "/admin/restaurant": "Settings",
    "/admin/audit": "Audit log",
  };
  if (titles[pathname]) {
    return titles[pathname];
  }
  if (pathname.startsWith("/admin/purchasing/")) {
    return "Purchase order";
  }
  if (pathname.startsWith("/admin/reports")) {
    return "Reports";
  }
  return "Restaurant";
}

const roleLabel: Record<StaffRole, string> = {
  owner: "Owner",
  manager: "Manager",
  cashier: "Cashier",
  captain: "Captain",
  kitchen: "Kitchen",
  inventory: "Inventory",
};

const liveLabel = {
  connecting: "Connecting",
  live: "Live",
  reconnecting: "Reconnecting",
  offline: "Offline",
} as const;

export function StaffShell({
  restaurantId,
  restaurantName,
  logo,
  primary,
  accent,
  role,
  userId,
  staffName,
  staffEmail,
  authDegraded = false,
  authDegradedDescription,
  startsOffline = false,
  terminals,
  selectedTerminalId,
  navCollapsed,
  children,
}: {
  restaurantId: string;
  restaurantName: string;
  logo: string;
  primary: string;
  accent: string;
  role: StaffRole;
  userId: string;
  staffName: string;
  staffEmail: string | null;
  /** Neon Auth could not be reached for this page: show Reconnecting. */
  authDegraded?: boolean;
  /** Why, from the till's network self-test; the general text when unset. */
  authDegradedDescription?: string;
  /** Made from the desktop till's saved data, without internet. */
  startsOffline?: boolean;
  terminals: { id: string; name: string }[];
  selectedTerminalId: string | null;
  navCollapsed: boolean;
  children: ReactNode;
}) {
  return (
    <>
      <FloorLiveProvider
        restaurantId={restaurantId}
        startsOffline={startsOffline}
      >
        <StaffFrame
          restaurantId={restaurantId}
          restaurantName={restaurantName}
          logo={logo}
          primary={primary}
          accent={accent}
          role={role}
          userId={userId}
          staffName={staffName}
          staffEmail={staffEmail}
          authDegraded={authDegraded}
          authDegradedDescription={authDegradedDescription}
          terminals={terminals}
          selectedTerminalId={selectedTerminalId}
          navCollapsed={navCollapsed}
        >
          {children}
        </StaffFrame>
      </FloorLiveProvider>
    </>
  );
}

function StaffFrame({
  restaurantId,
  restaurantName,
  logo,
  primary,
  accent,
  role,
  userId,
  staffName,
  staffEmail,
  authDegraded = false,
  authDegradedDescription,
  terminals,
  selectedTerminalId,
  navCollapsed,
  children,
}: {
  restaurantId: string;
  restaurantName: string;
  logo: string;
  primary: string;
  accent: string;
  role: StaffRole;
  userId: string;
  staffName: string;
  staffEmail: string | null;
  /** Neon Auth could not be reached for this page: show Reconnecting. */
  authDegraded?: boolean;
  /** Why, from the till's network self-test; the general text when unset. */
  authDegradedDescription?: string;
  terminals: { id: string; name: string }[];
  selectedTerminalId: string | null;
  navCollapsed: boolean;
  children: ReactNode;
}) {
  const live = useFloorLive();
  const pathname = usePathname();
  const { mode, setMode } = useColorMode();
  const [isSigningOut, startSignOut] = useTransition();
  const [, startTerminal] = useTransition();
  const [navIsCollapsed, setNavCollapsed] = useState(navCollapsed);
  const router = useRouter();
  const [pageTitle, setPageTitle] = useState<string | null>(null);

  /** Open orders to mention before signing out; 0 closes the question. */
  const [openOrders, setOpenOrders] = useState(0);

  /** This tab announces its own sign-out; reloading would cancel it. */
  const isLeaving = useRef(false);

  function signOutNow() {
    setOpenOrders(0);
    isLeaving.current = true;
    startSignOut(async () => {
      await clearClientSessionState();
      await signOut();
    });
  }

  /** The next cashier does not see this one's open orders, so say so first. */
  function handleSignOut() {
    const count = openOrderCount(restaurantId, userId);
    if (count > 0) {
      setOpenOrders(count);
      return;
    }
    signOutNow();
  }

  // The sidebar starts expanded at 1280px and wider; narrower windows
  // start collapsed. A choice the cashier made (the pos-nav cookie) wins.
  useEffect(() => {
    if (document.cookie.split("; ").some((c) => c.startsWith("pos-nav="))) {
      return;
    }
    const frame = requestAnimationFrame(() => {
      if (window.innerWidth < 1280) {
        setNavCollapsed(true);
      }
    });
    return () => cancelAnimationFrame(frame);
  }, []);

  // Other tabs reload when a different user signs in here or someone signs
  // out, so none keeps refreshing an old session.
  useEffect(() => {
    announceAuthChange({ type: "signed-in", userId });
    if (typeof BroadcastChannel === "undefined") {
      return;
    }
    const channel = new BroadcastChannel(AUTH_CHANNEL);
    channel.onmessage = (event) => {
      if (!isLeaving.current && needsReload(event.data, userId)) {
        window.location.reload();
      }
    };
    return () => channel.close();
  }, [userId]);

  useEffect(() => {
    if (live.retryTick > 0) {
      router.refresh();
    }
  }, [live.retryTick, router]);
  const destinations = linksForRole(role);
  const theme = useMemo(() => {
    if (
      primary === restaurantBrand.primary &&
      accent === restaurantBrand.accent
    ) {
      return builtRestaurantTheme;
    }
    return themeForRestaurant({ primary, accent, logo });
  }, [primary, accent, logo]);
  const canSeeDesk =
    role === "owner" ||
    role === "manager" ||
    role === "cashier" ||
    role === "captain";
  const terminal =
    terminals.find((item) => item.id === selectedTerminalId) ??
    terminals[0] ??
    null;

  const heading = pageTitle ?? titleFor(pathname);

  return (
    <PageTitleContext.Provider
      value={{ title: pageTitle, setTitle: setPageTitle }}
    >
      <PosMenuProvider>
        <Theme theme={theme} mode={mode}>
          <VStack gap={0} className="staff-frame">
            <StaffTopbar
              restaurantName={restaurantName}
              logo={logo}
              heading={heading}
              search={
                pathname === "/pos" ? null : (
                  <HeaderSearch destinations={destinations} />
                )
              }
              actions={
                <>
                  {canSeeDesk ? (
                    <ServiceDesk restaurantId={restaurantId} />
                  ) : null}
                  {canSeeDesk ? (
                    <NotificationCentre userId={userId} role={role} />
                  ) : (
                    <IconButton
                      label="Notifications, no unread"
                      icon={<AppIcon name="notifications" />}
                    />
                  )}
                  <AccountMenu
                    staffName={staffName}
                    roleName={roleLabel[role]}
                    email={staffEmail}
                    isDark={mode === "dark"}
                    isSigningOut={isSigningOut}
                    onSwitchCashier={() => router.push("/login")}
                    onToggleTheme={() =>
                      setMode(mode === "dark" ? "light" : "dark")
                    }
                    onSignOut={handleSignOut}
                  />
                </>
              }
            />
            <HStack
              gap={0}
              vAlign="stretch"
              className={
                navIsCollapsed ? "staff-window is-collapsed" : "staff-window"
              }
            >
              <VStack gap={1} className="staff-rail-wrap">
                <StaffNav
                  role={role}
                  collapsed={navIsCollapsed}
                  onToggle={() => setNavCollapsed((current) => !current)}
                  isSigningOut={isSigningOut}
                  onSignOut={handleSignOut}
                />
              </VStack>
              <VStack gap={0} className="staff-main" id="astryx-app-shell-main">
                <VStack
                  gap={3}
                  className={
                    pathname === "/pos"
                      ? "staff-body staff-body-pos"
                      : pathname.startsWith("/admin") ||
                          pathname === "/attendance" ||
                          pathname === "/shifts"
                        ? "staff-body staff-body-admin"
                        : "staff-body"
                  }
                >
                  <StaffSectionTabs role={role} />
                  <DesktopUpdate
                    role={role}
                    restaurantId={restaurantId}
                    userId={userId}
                  />
                  {TILL_PRINTS_KOTS ? (
                    <KitchenPrinter canChoose={role === "owner"} />
                  ) : null}
                  {authDegraded ? (
                    <Banner
                      status="info"
                      title="Reconnecting... You are still signed in."
                      description={
                        authDegradedDescription ??
                        "The sign-in service could not be reached for a moment. Your work is kept."
                      }
                      container="section"
                      collapsible={false}
                    />
                  ) : null}
                  {live.isOffline ? (
                    <Banner
                      status="warning"
                      title={
                        live.lastSynced
                          ? `Offline. Menu and tables as of ${new Date(live.lastSynced).toLocaleString("en-IN", { day: "numeric", month: "short", hour: "numeric", minute: "2-digit" })}.`
                          : "No internet. Bills cannot be saved. Your current order is kept on this computer."
                      }
                      description={
                        live.lastSynced
                          ? "Bills cannot be saved until the internet is back. Your current order is kept on this computer."
                          : undefined
                      }
                      container="section"
                      collapsible={false}
                    />
                  ) : live.justReconnected ? (
                    <Banner
                      status="success"
                      title="Back online"
                      description="Connection restored. Retrying pending updates."
                      container="section"
                      collapsible={false}
                    />
                  ) : live.state === "live" ||
                    live.state === "connecting" ? null : (
                    <Banner
                      status="info"
                      title={liveLabel[live.state]}
                      description="Live updates are paused. Tables and orders catch up when the connection returns. Billing still works."
                      container="section"
                      collapsible={false}
                    />
                  )}
                  {terminals.length > 1 ? (
                    <Selector
                      label="Terminal"
                      options={terminals.map((item) => ({
                        value: item.id,
                        label: item.name,
                      }))}
                      value={terminal?.id ?? null}
                      onChange={(value) => {
                        if (value) {
                          startTerminal(() => selectTerminal(value));
                        }
                      }}
                    />
                  ) : null}
                  <VStack gap={0} className="staff-page">
                    {children}
                  </VStack>
                </VStack>
                <ReferenceOverlay />
                <AlertDialog
                  isOpen={openOrders > 0}
                  onOpenChange={(isOpen) => {
                    if (!isOpen) {
                      setOpenOrders(0);
                    }
                  }}
                  title="Sign out with open orders?"
                  description={`You have ${openOrders} open ${openOrders === 1 ? "order" : "orders"} on this computer that ${openOrders === 1 ? "is" : "are"} not billed yet. The next cashier does not see ${openOrders === 1 ? "it" : "them"}. ${openOrders === 1 ? "It is" : "They are"} here when you sign in again.`}
                  actionLabel="Sign out"
                  onAction={signOutNow}
                />
              </VStack>
            </HStack>
          </VStack>
        </Theme>
      </PosMenuProvider>
    </PageTitleContext.Provider>
  );
}

function HeaderSearch({
  destinations,
}: {
  destinations: { href: string; label: string }[];
}) {
  return (
    <HStack gap={2} vAlign="center" className="staff-search-compact">
      <StaffSearch destinations={destinations} pagesOnly />
    </HStack>
  );
}
