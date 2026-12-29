"use client";

import { Button } from "@astryxdesign/core/Button";
import { HStack } from "@astryxdesign/core/Stack";
import Link from "next/link";
import type { KeyboardEvent } from "react";

import { AppIcon } from "@/components/icons/app-icon";
import { nextChoiceIndex } from "@/lib/ui/choice-keys";

/**
 * Separate buttons for a one-of-many choice, replacing sliding segmented
 * controls. Each option is its own bordered button with an 8px gap.
 * Selected: solid primary fill plus a check icon (choices only; the
 * navigation links show no check). Unselected: outlined.
 * No sliding highlight and no animation.
 *
 * - ChoiceButtons: a radio group (role="radiogroup" / "radio",
 *   aria-checked, arrow keys move and select). With isClearable it is a
 *   row of toggle buttons instead (aria-pressed): clicking the selected
 *   option clears it, so "nothing chosen" can be restored.
 *
 * States: enabled = outlined, dark text; selected = filled with a check;
 * disabled = 40% opacity, no hover, not-allowed cursor, and a tooltip with
 * the reason (disabledReason).
 * - ChoiceLinks: route-style sections (links with aria-current="page").
 */

export type ChoiceOption = {
  value: string;
  label: string;
  isDisabled?: boolean;
  /** Why the option is off; shown as its tooltip. */
  disabledReason?: string;
};

export type ChoiceSize = "pos" | "default";

/** "tabs": a row of equal section tabs. The current one is filled with the
 * same tint as the selected sidebar item. "choices": bordered buttons with
 * a check on the selected one. */
export type ChoiceAppearance = "choices" | "tabs";

function groupClass(
  size: ChoiceSize,
  isFill: boolean,
  className?: string,
  appearance: ChoiceAppearance = "choices",
) {
  return [
    appearance === "tabs" ? "nav-tabs" : "choice-buttons",
    appearance === "tabs" ? null : `choice-buttons-${size}`,
    isFill ? "choice-buttons-fill" : null,
    className,
  ]
    .filter(Boolean)
    .join(" ");
}

const check = <AppIcon name="check" size="sm" />;

export function ChoiceButtons({
  label,
  value,
  options,
  onChange,
  size = "default",
  isFill = false,
  appearance = "choices",
  isClearable = false,
  className,
}: {
  /** Accessible name of the group. */
  label: string;
  value: string;
  options: readonly ChoiceOption[];
  onChange: (value: string) => void;
  /** "pos": 44px tall for the till; "default": 36px. */
  size?: ChoiceSize;
  /** Share the row equally between options. */
  isFill?: boolean;
  /** "tabs" for switching sections of a page. */
  appearance?: ChoiceAppearance;
  /**
   * Toggle buttons (aria-pressed): clicking the selected option calls
   * onChange("") to clear the choice.
   */
  isClearable?: boolean;
  className?: string;
}) {
  const isTabs = appearance === "tabs";
  const selectedIndex = options.findIndex((option) => option.value === value);
  const tabStop =
    selectedIndex >= 0
      ? selectedIndex
      : options.findIndex((option) => !option.isDisabled);

  function onKeyDown(event: KeyboardEvent<HTMLElement>) {
    if (isClearable) {
      return;
    }
    const next = nextChoiceIndex(
      options.map((option) => Boolean(option.isDisabled)),
      selectedIndex,
      event.key,
    );
    const option = next === null ? undefined : options[next];
    if (next === null || !option) {
      return;
    }
    event.preventDefault();
    onChange(option.value);
    event.currentTarget
      .querySelectorAll<HTMLElement>('[role="radio"]')
      [next]?.focus();
  }

  return (
    <HStack
      gap={2}
      wrap="wrap"
      role={isClearable ? "group" : "radiogroup"}
      aria-label={label}
      onKeyDown={onKeyDown}
      className={groupClass(size, isFill, className, appearance)}
    >
      {options.map((option, index) => {
        const isSelected = option.value === value;
        return (
          <Button
            key={option.value}
            label={option.label}
            role={isClearable ? undefined : "radio"}
            aria-checked={isClearable ? undefined : isSelected}
            aria-pressed={isClearable ? isSelected : undefined}
            tabIndex={isClearable || index === tabStop ? 0 : -1}
            variant={isTabs ? "ghost" : isSelected ? "primary" : "secondary"}
            size={size === "pos" ? "md" : "sm"}
            isDisabled={option.isDisabled}
            tooltip={
              option.isDisabled
                ? (option.disabledReason ?? undefined)
                : undefined
            }
            icon={isSelected && !isTabs ? check : undefined}
            className={isTabs ? "nav-tab" : "choice-button"}
            onClick={() => {
              if (option.isDisabled) {
                return;
              }
              if (!isSelected) {
                onChange(option.value);
              } else if (isClearable) {
                onChange("");
              }
            }}
          />
        );
      })}
    </HStack>
  );
}

export function ChoiceLinks({
  label,
  value,
  options,
  size = "default",
  className,
}: {
  label: string;
  /** The href of the current section. */
  value: string;
  options: readonly { href: string; label: string }[];
  size?: ChoiceSize;
  className?: string;
}) {
  return (
    <HStack
      gap={2}
      wrap="wrap"
      role="navigation"
      aria-label={label}
      className={groupClass(size, false, className, "tabs")}
    >
      {options.map((option) => {
        const isCurrent = option.href === value;
        return (
          <Button
            key={option.href}
            label={option.label}
            as={Link}
            href={option.href}
            aria-current={isCurrent ? "page" : undefined}
            variant="ghost"
            size={size === "pos" ? "md" : "sm"}
            className="nav-tab"
          />
        );
      })}
    </HStack>
  );
}
