"use client";

import { Button } from "@astryxdesign/core/Button";
import { Grid } from "@astryxdesign/core/Grid";
import { VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import { useEffect, useRef, useState } from "react";

const KEYS = [
  "1",
  "2",
  "3",
  "4",
  "5",
  "6",
  "7",
  "8",
  "9",
  ".",
  "0",
  "backspace",
] as const;

/** Below this height the keys would be too small to click. */
export const KEYPAD_MIN_HEIGHT = 150;

/**
 * The checkout keypad. It takes whatever height is left in the payment
 * column and its keys shrink with it, so the popup never scrolls. With less
 * than 150px left it steps aside for a keyboard hint.
 */
export function CheckoutKeypad({
  onKey,
  numLockOff,
  enterHint,
}: {
  onKey: (key: string) => void;
  numLockOff: boolean;
  /** What Enter does now, such as "Enter to complete". */
  enterHint: string;
}) {
  const areaRef = useRef<HTMLElement | null>(null);
  const [isTight, setIsTight] = useState(false);

  useEffect(() => {
    const area = areaRef.current;
    if (!area || typeof ResizeObserver === "undefined") {
      return;
    }
    const observer = new ResizeObserver(([entry]) => {
      if (entry) {
        setIsTight(entry.contentRect.height < KEYPAD_MIN_HEIGHT);
      }
    });
    observer.observe(area);
    return () => observer.disconnect();
  }, []);

  return (
    <VStack gap={1} className="pos-keypad-area">
      <VStack gap={0} ref={areaRef} className="pos-keypad-space">
        {isTight ? (
          <Text type="supporting" className="pos-keypad-hint">
            Use the keyboard or numpad
          </Text>
        ) : (
          <Grid columns={3} gap={1} className="pos-keypad" aria-label="Keypad">
            {KEYS.map((key) => (
              <Button
                key={key}
                label={key === "backspace" ? "Delete digit" : key}
                variant="secondary"
                size="lg"
                tabIndex={-1}
                onClick={() => onKey(key)}
              >
                {key === "backspace" ? "⌫" : key}
              </Button>
            ))}
          </Grid>
        )}
      </VStack>
      {numLockOff ? (
        <Text role="alert" className="pos-numlock">
          Num Lock is off
        </Text>
      ) : isTight ? null : (
        <Text type="supporting" className="pos-keypad-hint">
          Keyboard or numpad · {enterHint}
        </Text>
      )}
    </VStack>
  );
}
