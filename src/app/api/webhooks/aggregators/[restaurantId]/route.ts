import { NextResponse } from "next/server";

import {
  aggregatorEventId,
  aggregatorWebhooksEnabled,
  aggregatorWebhookSignature,
  isFreshAggregatorTimestamp,
  signaturesMatch,
} from "@/lib/aggregator-webhook";
import { adminRpc } from "@/lib/db/admin";

export async function POST(
  request: Request,
  context: { params: Promise<{ restaurantId: string }> },
) {
  if (!aggregatorWebhooksEnabled()) {
    return NextResponse.json({ error: "Not found" }, { status: 404 });
  }
  const secret = process.env.AGGREGATOR_WEBHOOK_SECRET;
  if (!secret || secret.length < 16) {
    return NextResponse.json({ error: "NOT_CONFIGURED" }, { status: 404 });
  }
  const { restaurantId } = await context.params;
  if (
    !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(
      restaurantId,
    )
  ) {
    return NextResponse.json({ error: "NOT_CONFIGURED" }, { status: 404 });
  }
  const timestamp = request.headers.get("x-aggregator-timestamp");
  if (!isFreshAggregatorTimestamp(timestamp)) {
    return NextResponse.json(
      { error: "Invalid or expired webhook timestamp" },
      { status: 401 },
    );
  }
  const raw = await request.text();
  const digest = aggregatorWebhookSignature(secret, timestamp, raw);
  if (!signaturesMatch(digest, request.headers.get("x-aggregator-signature"))) {
    return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  }
  let payload: unknown;
  try {
    payload = JSON.parse(raw);
  } catch {
    return NextResponse.json(
      { error: "Event payload must be an object" },
      { status: 400 },
    );
  }
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) {
    return NextResponse.json(
      { error: "Event payload must be an object" },
      { status: 400 },
    );
  }
  if (!aggregatorEventId(payload)) {
    return NextResponse.json(
      { error: "Event payload requires an event id" },
      { status: 400 },
    );
  }
  const recorded = await adminRpc("record_aggregator_event", {
    p_restaurant_id: restaurantId,
    p_payload: payload,
  });
  if (recorded.error) {
    return NextResponse.json(
      { error: recorded.error.message },
      { status: 400 },
    );
  }
  const duplicate =
    recorded.data &&
    typeof recorded.data === "object" &&
    "duplicate" in recorded.data &&
    recorded.data.duplicate === true;
  if (duplicate) {
    return NextResponse.json({ error: "Duplicate event" }, { status: 409 });
  }
  const stored =
    recorded.data &&
    typeof recorded.data === "object" &&
    "stored" in recorded.data &&
    recorded.data.stored === true;
  if (!stored) {
    return NextResponse.json({ error: "NOT_CONFIGURED" }, { status: 404 });
  }
  return NextResponse.json({ stored: true }, { status: 202 });
}
