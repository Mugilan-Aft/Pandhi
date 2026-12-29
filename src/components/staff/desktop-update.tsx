"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { ProgressBar } from "@astryxdesign/core/ProgressBar";
import { VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import { useCallback, useEffect, useState } from "react";

import { AppDialog } from "@/components/staff/app-dialog";
import type { StaffRole } from "@/lib/auth/nav";
import {
  currentBlockers,
  useSettledBlockers,
} from "@/lib/desktop/update-blockers";
import {
  hasDesktopShell,
  installUpdate,
  readUpdateStatus,
} from "@/lib/desktop/update-bridge";
import {
  blockReason,
  parseSnooze,
  progressText,
  SNOOZE_MS,
  updateView,
  type Snooze,
  type UpdateBlocker,
  type UpdateProgress,
  type UpdateStatus,
} from "@/lib/desktop/update-policy";
import { openOrderCount } from "@/lib/pos/cart-storage";

const SNOOZE_KEY = "pos-update-later";
/** The shell checks every 6 hours; the page re-reads its answer this often. */
const STATUS_EVERY_MS = 10 * 60 * 1000;
/** Carts live in localStorage; re-read them this often while the dialog is open. */
const CART_EVERY_MS = 1_000;

function readSnooze(): Snooze | null {
  try {
    return parseSnooze(window.localStorage.getItem(SNOOZE_KEY));
  } catch {
    return null;
  }
}

/**
 * In-app updates on the desktop till (docs/desktop-updates.md). Renders
 * nothing in a browser. Owners and managers get the Update available dialog;
 * everyone else only a dismissible "ask your admin" banner, and only for a
 * mandatory release.
 */
export function DesktopUpdate({
  role,
  restaurantId,
  userId,
}: {
  role: StaffRole;
  restaurantId: string;
  userId: string;
}) {
  const [status, setStatus] = useState<UpdateStatus | null>(null);
  const [snooze, setSnooze] = useState<Snooze | null>(null);
  const [now, setNow] = useState(0);
  const [progress, setProgress] = useState<UpdateProgress | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [hasCart, setHasCart] = useState(false);
  const blockers = useSettledBlockers();

  const refresh = useCallback(async () => {
    const next = await readUpdateStatus();
    setSnooze(readSnooze());
    setNow(Date.now());
    setStatus(next);
  }, []);

  useEffect(() => {
    if (!hasDesktopShell()) {
      return;
    }
    const first = setTimeout(() => void refresh(), 0);
    const timer = setInterval(() => void refresh(), STATUS_EVERY_MS);
    return () => {
      clearTimeout(first);
      clearInterval(timer);
    };
  }, [refresh]);

  const view = updateView({ role, status, snooze, now });
  const isDialog = view.kind === "dialog";

  useEffect(() => {
    if (!isDialog) {
      return;
    }
    const check = () => setHasCart(openOrderCount(restaurantId, userId) > 0);
    check();
    const timer = setInterval(check, CART_EVERY_MS);
    return () => clearInterval(timer);
  }, [isDialog, restaurantId, userId]);

  if (view.kind === "none" || !status) {
    return null;
  }

  if (view.kind === "ask-admin") {
    return (
      <Banner
        status="info"
        title={`Update ${view.version} is required on this till.`}
        description="Ask your admin to update this till. Billing works as usual until then."
        container="section"
        collapsible={false}
        isDismissable
        dismissLabel="Hide this message"
      />
    );
  }

  const version = view.version;
  const isBusy = progress !== null || status.installing;
  const allBlockers: UpdateBlocker[] = hasCart
    ? [...blockers, "cart"]
    : [...blockers];
  const reason = blockReason(allBlockers);

  function later() {
    if (isBusy) {
      return;
    }
    const next = { version, until: Date.now() + SNOOZE_MS };
    try {
      window.localStorage.setItem(SNOOZE_KEY, JSON.stringify(next));
    } catch {
      // Private storage full: the dialog just comes back sooner.
    }
    setSnooze(next);
    setNow(Date.now());
  }

  async function updateNow() {
    // The display waits a moment before showing a short print; check now.
    const live: UpdateBlocker[] = [...currentBlockers()];
    if (openOrderCount(restaurantId, userId) > 0) {
      live.push("cart");
    }
    const liveReason = blockReason(live);
    if (liveReason) {
      setError(liveReason);
      return;
    }
    setError(null);
    setProgress({ phase: "downloading", downloaded: 0, total: null });
    const message = await installUpdate(setProgress);
    // Only failures return: on success the app closes and restarts.
    setProgress(null);
    setError(message);
    void refresh();
  }

  return (
    <AppDialog
      isOpen
      onOpenChange={(isOpen) => {
        if (!isOpen) {
          later();
        }
      }}
      title="Update available"
      subtitle={`Version ${view.version} (this till runs ${status.currentVersion})`}
      purpose="info"
      hasClose={!isBusy}
      footer={
        <>
          <Button
            label="Later"
            variant="secondary"
            isDisabled={isBusy}
            onClick={later}
          />
          <Button
            label="Update now"
            variant="primary"
            isDisabled={reason !== null && !isBusy}
            isLoading={isBusy}
            onClick={() => void updateNow()}
          />
        </>
      }
    >
      <VStack gap={3}>
        {status.notes ? (
          <VStack gap={1}>
            <Text weight="semibold">What is new</Text>
            <Text>{status.notes}</Text>
          </VStack>
        ) : null}
        <Text color="secondary">
          The update takes a few minutes. The app closes, installs and opens
          again. Settings, printers, sign-in and open carts are kept.
        </Text>
        {progress ? (
          <VStack gap={1}>
            <ProgressBar
              label="Update progress"
              value={
                progress.phase === "downloading" && progress.total
                  ? progress.downloaded
                  : 0
              }
              max={
                progress.phase === "downloading" && progress.total
                  ? progress.total
                  : 100
              }
              isIndeterminate={
                progress.phase === "installing" || !progress.total
              }
              hasValueLabel
            />
            <Text role="status">{progressText(progress)}</Text>
          </VStack>
        ) : null}
        {reason && !isBusy ? <Text role="note">{reason}</Text> : null}
        {error ? (
          <Banner
            status="error"
            title="The update did not install."
            description={error}
            container="card"
            collapsible={false}
          />
        ) : null}
      </VStack>
    </AppDialog>
  );
}
