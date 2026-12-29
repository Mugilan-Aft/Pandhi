/** Change signals the staff screens subscribe to. */
export const LIVE_TOPICS = ["floor", "kitchen", "service", "notices"] as const;

export type LiveTopic = (typeof LIVE_TOPICS)[number];

export function isLiveTopic(value: unknown): value is LiveTopic {
  return (
    typeof value === "string" &&
    (LIVE_TOPICS as readonly string[]).includes(value)
  );
}

export type LiveTickRow = { version: string };
