/**
 * Arrow-key movement in a group of choice buttons (radio group pattern).
 * Right/Down go to the next enabled option, Left/Up to the previous one,
 * both wrapping; Home and End go to the first and last enabled option.
 * Returns null for any other key, or when no option is enabled.
 */
export function nextChoiceIndex(
  disabled: readonly boolean[],
  current: number,
  key: string,
): number | null {
  const enabled = disabled.flatMap((isDisabled, index) =>
    isDisabled ? [] : [index],
  );
  if (enabled.length === 0) {
    return null;
  }
  const first = enabled[0] as number;
  const last = enabled[enabled.length - 1] as number;

  switch (key) {
    case "Home":
      return first;
    case "End":
      return last;
    case "ArrowRight":
    case "ArrowDown":
      return enabled.find((index) => index > current) ?? first;
    case "ArrowLeft":
    case "ArrowUp": {
      if (current < 0) {
        return last;
      }
      const before = enabled.filter((index) => index < current);
      return before.length > 0 ? (before[before.length - 1] as number) : last;
    }
    default:
      return null;
  }
}
