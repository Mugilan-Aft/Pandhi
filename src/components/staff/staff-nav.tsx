"use client";

import { Tooltip } from "@astryxdesign/core/Tooltip";
import Link from "next/link";
import { usePathname, useSearchParams } from "next/navigation";

import { AppIcon } from "@/components/icons/app-icon";
import { ChoiceLinks } from "@/components/staff/choice-buttons";
import {
  currentSidebarHref,
  linksForRole,
  sectionTabsForPath,
  sidebarItemsForRole,
  type NavTab,
  type StaffRole,
} from "@/lib/auth/nav";

const navCookie = "pos-nav";
/** Sidebar tooltips appear after 150 ms. */
const TOOLTIP_DELAY_MS = 150;

export { linksForRole };

function writeNavCookie(collapsed: boolean) {
  document.cookie = `${navCookie}=${collapsed ? "collapsed" : "expanded"}; Path=/; Max-Age=31536000; SameSite=Lax`;
}

export function StaffNav({
  role,
  collapsed,
  onToggle,
  isSigningOut,
  onSignOut,
}: {
  role: StaffRole;
  collapsed: boolean;
  onToggle: () => void;
  isSigningOut: boolean;
  onSignOut: () => void;
}) {
  const pathname = usePathname();
  const isCollapsed = collapsed;
  const items = sidebarItemsForRole(role);
  const currentHref = currentSidebarHref(items, pathname);

  function toggle() {
    writeNavCookie(!isCollapsed);
    onToggle();
  }

  return (
    <nav
      className={isCollapsed ? "staff-rail is-collapsed" : "staff-rail"}
      aria-label="Staff"
      data-collapsed={isCollapsed ? "true" : "false"}
    >
      {items.map((item) => {
        const isCurrent = item.href === currentHref;
        return (
          <Tooltip
            key={`${item.href}:${item.label}`}
            content={item.label}
            placement="end"
            delay={TOOLTIP_DELAY_MS}
          >
            <Link
              className="staff-rail-link"
              href={item.href}
              aria-label={item.label}
              aria-current={isCurrent ? "page" : undefined}
            >
              <AppIcon name={item.icon} size="md" />
              {isCollapsed ? null : (
                <span className="staff-rail-label" aria-hidden="true">
                  {item.label}
                </span>
              )}
            </Link>
          </Tooltip>
        );
      })}
      <Tooltip
        content={isCollapsed ? "Expand sidebar" : "Collapse sidebar"}
        placement="end"
        delay={TOOLTIP_DELAY_MS}
      >
        <button
          type="button"
          className="staff-rail-link staff-rail-pin"
          aria-label={isCollapsed ? "Expand sidebar" : "Collapse sidebar"}
          onClick={toggle}
        >
          <AppIcon name={isCollapsed ? "expand" : "collapse"} size="md" />
          {isCollapsed ? null : (
            <span className="staff-rail-label" aria-hidden="true">
              Collapse
            </span>
          )}
        </button>
      </Tooltip>
      <Tooltip content="Sign out" placement="end" delay={TOOLTIP_DELAY_MS}>
        <button
          type="button"
          className="staff-rail-link staff-rail-signout"
          aria-label="Sign out"
          disabled={isSigningOut}
          onClick={onSignOut}
        >
          <AppIcon name="signOut" size="md" />
          {isCollapsed ? null : (
            <span className="staff-rail-label" aria-hidden="true">
              Sign out
            </span>
          )}
        </button>
      </Tooltip>
    </nav>
  );
}

export function StaffSectionTabs({ role }: { role: StaffRole }) {
  const pathname = usePathname();
  const search = useSearchParams();
  const tab = search.get("tab");
  const section = sectionTabsForPath(role, pathname, tab);
  if (!section) {
    return null;
  }
  return (
    <SectionTabs
      label={section.label}
      value={section.value}
      options={section.options}
    />
  );
}

function SectionTabs({
  label,
  value,
  options,
}: {
  label: string;
  value: string;
  options: readonly NavTab[];
}) {
  return (
    <ChoiceLinks
      label={label}
      value={value}
      options={options.map((item) => ({ href: item.href, label: item.label }))}
    />
  );
}
