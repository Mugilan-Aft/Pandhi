"use client";

import { Badge } from "@astryxdesign/core/Badge";
import { Button } from "@astryxdesign/core/Button";
import { ContextMenu } from "@astryxdesign/core/ContextMenu";
import { Icon } from "@astryxdesign/core/Icon";
import { HStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import { useCallback, useEffect, useRef, useState } from "react";

import { AppIcon } from "@/components/icons/app-icon";
import { MAX_TABS, tabItemCount, tabTitle } from "@/lib/pos/order-tabs";

type WorkspaceTab = {
  id: string;
  number: number;
  lines: readonly { qty: number }[];
  customer: { name?: string | null } | null;
  label?: string | null;
};

/**
 * Browser-style tabs across the top of the POS. Each tab is a whole
 * workspace (cart, customer, catalog place). The active tab joins the page
 * below it; the others sit a shade darker. Click switches, the x closes
 * (always on the active tab, on hover or focus for the rest), a middle
 * click closes, and a right click offers Close and Close others.
 * Keyboard: F2 new tab, Alt+1..8 switch, Alt+W close.
 */
export function WorkspaceTabs({
  tabs,
  activeId,
  onSwitch,
  onNew,
  onClose,
  onCloseOthers,
}: {
  tabs: readonly WorkspaceTab[];
  activeId: string;
  onSwitch: (id: string) => void;
  onNew: () => void;
  onClose: (id: string) => void;
  onCloseOthers: (id: string) => void;
}) {
  const scrollRef = useRef<HTMLElement | null>(null);
  const [edges, setEdges] = useState({ left: false, right: false });
  const isFull = tabs.length >= MAX_TABS;

  const measure = useCallback(() => {
    const strip = scrollRef.current;
    if (!strip) {
      return;
    }
    const left = strip.scrollLeft > 1;
    const right = strip.scrollLeft + strip.clientWidth < strip.scrollWidth - 1;
    setEdges((current) =>
      current.left === left && current.right === right
        ? current
        : { left, right },
    );
  }, []);

  useEffect(() => {
    const strip = scrollRef.current;
    if (!strip) {
      return;
    }
    measure();
    strip.addEventListener("scroll", measure, { passive: true });
    const observer =
      typeof ResizeObserver === "undefined"
        ? null
        : new ResizeObserver(measure);
    observer?.observe(strip);
    return () => {
      strip.removeEventListener("scroll", measure);
      observer?.disconnect();
    };
  }, [measure]);

  // Keep the active tab in view, and re-check the arrows when tabs change.
  useEffect(() => {
    scrollRef.current
      ?.querySelector<HTMLElement>(`[data-tab-id="${activeId}"]`)
      ?.scrollIntoView({ block: "nearest", inline: "nearest" });
    measure();
  }, [activeId, tabs.length, measure]);

  function scrollBy(direction: -1 | 1) {
    scrollRef.current?.scrollBy({ left: direction * 160, behavior: "smooth" });
  }

  return (
    <HStack
      gap={1}
      vAlign="end"
      width="100%"
      role="group"
      aria-label="Open orders"
      className="pos-workspace"
    >
      {edges.left ? (
        <Button
          label="Scroll tabs left"
          tooltip="Scroll tabs left"
          isIconOnly
          variant="ghost"
          size="sm"
          icon={<Icon icon="chevronLeft" size="sm" aria-hidden />}
          className="pos-ws-arrow"
          onClick={() => scrollBy(-1)}
        />
      ) : null}
      <HStack gap={1} vAlign="end" ref={scrollRef} className="pos-ws-scroll">
        {tabs.map((tab, index) => {
          const isActive = tab.id === activeId;
          const count = tabItemCount(tab);
          const title = tabTitle(tab);
          const items = `${count} ${count === 1 ? "item" : "items"}`;
          return (
            <ContextMenu
              key={tab.id}
              label={`${title} tab`}
              size="sm"
              items={[
                { label: "Close", onClick: () => onClose(tab.id) },
                {
                  label: "Close others",
                  isDisabled: tabs.length < 2,
                  onClick: () => onCloseOthers(tab.id),
                },
              ]}
            >
              <HStack
                gap={0}
                vAlign="center"
                className="pos-ws-tab"
                data-tab-id={tab.id}
                data-active={isActive ? "true" : undefined}
                onMouseDown={(event) => {
                  // Middle button: no autoscroll, close on release.
                  if (event.button === 1) {
                    event.preventDefault();
                  }
                }}
                onAuxClick={(event) => {
                  if (event.button === 1) {
                    event.preventDefault();
                    onClose(tab.id);
                  }
                }}
              >
                <Button
                  label={`${title}, ${items}`}
                  aria-current={isActive ? "true" : undefined}
                  aria-keyshortcuts={index < 8 ? `Alt+${index + 1}` : undefined}
                  variant="ghost"
                  size="sm"
                  className="pos-ws-tab-main"
                  onClick={() => onSwitch(tab.id)}
                >
                  <HStack gap={2} vAlign="center" className="pos-ws-tab-label">
                    <Text maxLines={1} className="pos-ws-tab-title">
                      {title}
                    </Text>
                    <Badge label={String(count)} className="pos-ws-tab-count" />
                  </HStack>
                </Button>
                <Button
                  label={`Close ${title}, ${items}`}
                  tooltip={`Close ${title}, ${items}`}
                  isIconOnly
                  variant="ghost"
                  size="sm"
                  icon={<Icon icon="close" size="xsm" aria-hidden />}
                  aria-keyshortcuts={isActive ? "Alt+W" : undefined}
                  className="pos-ws-tab-close"
                  onClick={() => onClose(tab.id)}
                />
              </HStack>
            </ContextMenu>
          );
        })}
        <Button
          label="New order (F2)"
          isIconOnly
          variant="ghost"
          size="sm"
          aria-keyshortcuts="F2"
          isDisabled={isFull}
          tooltip={isFull ? `Up to ${MAX_TABS} open orders` : "New order (F2)"}
          icon={<AppIcon name="add" />}
          className="pos-ws-new"
          onClick={onNew}
        />
      </HStack>
      {edges.right ? (
        <Button
          label="Scroll tabs right"
          tooltip="Scroll tabs right"
          isIconOnly
          variant="ghost"
          size="sm"
          icon={<Icon icon="chevronRight" size="sm" aria-hidden />}
          className="pos-ws-arrow"
          onClick={() => scrollBy(1)}
        />
      ) : null}
    </HStack>
  );
}
