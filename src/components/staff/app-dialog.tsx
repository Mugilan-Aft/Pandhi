"use client";

import type { ReactNode } from "react";
import { Dialog, DialogHeader } from "@astryxdesign/core/Dialog";
import { Layout, LayoutContent, LayoutFooter } from "@astryxdesign/core/Layout";
import { HStack } from "@astryxdesign/core/Stack";

/**
 * The one dialog frame for the staff app.
 *
 * - One 24px padding (spacing-6) for the title, the body and the footer, so
 *   their left edges line up.
 * - The title is 20/600 (the theme sets it on the dialog header) and the
 *   close button is centred on the title's first line.
 * - The body scrolls inside a max height; the title and the footer stay put.
 * - The footer puts `footer` (the actions) at the end and `footerStart` (a
 *   destructive text action, for example) at the start.
 */
export function AppDialog({
  isOpen,
  onOpenChange,
  title,
  subtitle,
  titleEnd,
  children,
  footer,
  footerStart,
  width = 480,
  maxHeight = "min(88dvh, 760px)",
  purpose = "form",
  hasClose = true,
  bodyLabel,
}: {
  isOpen: boolean;
  onOpenChange: (isOpen: boolean) => void;
  /** Inline content only: it renders inside the dialog's h2 and names it. */
  title: ReactNode;
  subtitle?: ReactNode;
  /** Content on the title row, before the close button. */
  titleEnd?: ReactNode;
  children?: ReactNode;
  footer?: ReactNode;
  footerStart?: ReactNode;
  width?: number | string;
  maxHeight?: number | string;
  purpose?: "form" | "info" | "required";
  hasClose?: boolean;
  /** Names the body when it scrolls; defaults to the title when it is text. */
  bodyLabel?: string;
}) {
  const hasFooter = footer != null || footerStart != null;
  return (
    <Dialog
      isOpen={isOpen}
      onOpenChange={onOpenChange}
      purpose={purpose}
      width={width}
      maxHeight={maxHeight}
      padding={6}
    >
      <Layout
        height="auto"
        header={
          <DialogHeader
            title={title}
            subtitle={subtitle}
            endContent={titleEnd}
            hasDivider={false}
            onOpenChange={hasClose ? () => onOpenChange(false) : undefined}
          />
        }
        content={
          <LayoutContent
            label={bodyLabel ?? (typeof title === "string" ? title : "Details")}
          >
            {children}
          </LayoutContent>
        }
        footer={
          hasFooter ? (
            <LayoutFooter>
              <HStack gap={2} vAlign="center" hAlign="between" wrap="wrap">
                <HStack gap={2} vAlign="center">
                  {footerStart}
                </HStack>
                <HStack gap={2} vAlign="center" wrap="wrap">
                  {footer}
                </HStack>
              </HStack>
            </LayoutFooter>
          ) : undefined
        }
      />
    </Dialog>
  );
}
