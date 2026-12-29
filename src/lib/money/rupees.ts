/** Parse one typed rupee amount into paise. This does not add amounts together. */
export function rupeesToPaise(input: string): number | null {
  const match = /^(\d{1,7})(?:\.(\d{1,2}))?$/.exec(input.trim());
  if (!match) {
    return null;
  }
  const whole = Number(match[1]) * 100;
  const fraction = Number((match[2] ?? "").padEnd(2, "0"));
  return whole + fraction;
}
