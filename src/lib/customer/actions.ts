"use server";

import { createHash } from "node:crypto";
import { headers } from "next/headers";

import {
  customerFeedbackSchema,
  customerMenuSchema,
  customerOrderRefSchema,
  customerOrderSchema,
  customerServiceSchema,
  customerTokenSchema,
  placeCustomerOrderSchema,
  PRICES_CHANGED_MESSAGE,
  type CustomerMenu,
  type CustomerOrder,
} from "@/lib/customer/schema";
import { adminRpc } from "@/lib/db/admin";
import { menuImageUrl } from "@/lib/menu/items";

const knownErrors = [
  "This table link is not valid",
  PRICES_CHANGED_MESSAGE,
  "Too many requests. Wait a moment and try again.",
  "Staff have already been notified.",
  "Requests are temporarily unavailable. Please try again.",
  "Add at least one item",
  "Each line needs a variant and a whole-number quantity",
  "Quantity is too large",
  "Variant was not found",
  "Item is not available",
  "Add-ons must be a list",
  "An add-on was repeated",
  "Add-on was not found on this item",
  "Add-on selection does not match the group",
  "Choose a rating from 1 to 5",
  "This order was not found",
  "You can rate this order after it is paid",
  "That request is not recognised",
  "This restaurant cannot take an order yet",
];

function publicError(
  error: { message: string } | null,
  fallback: string,
): string {
  const message = error?.message ?? "";
  const known = knownErrors.find((item) => message.includes(item));
  if (!known) {
    return fallback;
  }
  return known.endsWith(".") ? known : `${known}.`;
}

async function clientIp(): Promise<string> {
  const incoming = await headers();
  const forwarded = incoming.get("x-forwarded-for");
  const first =
    incoming.get("x-real-ip")?.trim() ||
    forwarded?.split(",")[0]?.trim() ||
    "local";
  return first.slice(0, 64);
}

async function checkCustomerActionIpRate(
  action:
    | "place_customer_order"
    | "call_staff"
    | "request_bill"
    | "customer_feedback",
): Promise<string | null> {
  const ipHash = createHash("sha256")
    .update(await clientIp())
    .digest("hex");
  const { data, error } = await adminRpc("consume_customer_action_ip_rate", {
    p_action: action,
    p_ip_hash: ipHash,
  });

  if (error) {
    console.error("Customer action IP throttle failed", {
      action,
      message: error.message,
    });
    return "Requests are temporarily unavailable. Please try again.";
  }
  if (!data) {
    console.warn("Customer action IP rate limit reached", { action });
    return "Too many requests. Wait a moment and try again.";
  }
  return null;
}

function returnedActionError(data: unknown): string | null {
  if (
    data &&
    typeof data === "object" &&
    !Array.isArray(data) &&
    "error" in data &&
    typeof data.error === "string"
  ) {
    return publicError(
      { message: data.error },
      "The request could not be sent.",
    );
  }
  return null;
}

export async function loadCustomerMenu(
  token: string,
): Promise<
  | { ok: true; menu: CustomerMenu }
  | { ok: false; reason: "invalid" | "unavailable" }
> {
  const parsed = customerTokenSchema.safeParse(token);
  if (!parsed.success) {
    return { ok: false, reason: "invalid" };
  }
  try {
    const { data, error } = await adminRpc("customer_menu", {
      p_qr_token: parsed.data,
    });
    if (error) {
      const reason = error.message.includes("This table link is not valid")
        ? "invalid"
        : "unavailable";
      return { ok: false, reason };
    }
    const menu = customerMenuSchema.safeParse(data);
    if (!menu.success) {
      return { ok: false, reason: "unavailable" };
    }
    return {
      ok: true,
      menu: {
        ...menu.data,
        items: menu.data.items.map((item) => ({
          ...item,
          imageUrl: menuImageUrl(item.imagePath ?? null) ?? null,
        })),
      },
    };
  } catch {
    return { ok: false, reason: "unavailable" };
  }
}

export async function placeCustomerOrder(
  token: string,
  lines: unknown,
): Promise<{ order: CustomerOrder | null; error: string | null }> {
  const parsed = placeCustomerOrderSchema.safeParse({ token, lines });
  if (!parsed.success) {
    return { order: null, error: "Check the items and try again." };
  }
  const rateError = await checkCustomerActionIpRate("place_customer_order");
  if (rateError) {
    return { order: null, error: rateError };
  }
  const { data, error } = await adminRpc("place_customer_order", {
    p_qr_token: parsed.data.token,
    p_lines: parsed.data.lines.map((line) => ({
      variant_id: line.variantId,
      addon_ids: line.addonIds,
      qty: line.qty,
      ...(line.seenUnitPaise === undefined
        ? {}
        : { seen_unit_paise: line.seenUnitPaise }),
    })),
    p_ip: await clientIp(),
  });
  if (error) {
    return {
      order: null,
      error: publicError(error, "The order could not be placed."),
    };
  }
  const returnedError = returnedActionError(data);
  if (returnedError) {
    return { order: null, error: returnedError };
  }
  const order = customerOrderSchema.safeParse(data);
  if (!order.success) {
    return { order: null, error: "The order could not be placed." };
  }
  return { order: order.data, error: null };
}

export async function customerOrderStatus(
  token: string,
  orderRef: string,
): Promise<{ order: CustomerOrder | null }> {
  const parsedToken = customerTokenSchema.safeParse(token);
  const parsedRef = customerOrderRefSchema.safeParse(orderRef);
  if (!parsedToken.success || !parsedRef.success) {
    return { order: null };
  }
  const { data, error } = await adminRpc("customer_order_status", {
    p_qr_token: parsedToken.data,
    p_order_ref: parsedRef.data,
  });
  if (error || data == null) {
    return { order: null };
  }
  const order = customerOrderSchema.safeParse(data);
  return { order: order.success ? order.data : null };
}

export async function customerServiceRequest(
  token: string,
  kind: "call_staff" | "request_bill",
): Promise<{ error: string | null }> {
  const parsed = customerServiceSchema.safeParse({ token, kind });
  if (!parsed.success) {
    return { error: "This table link is not valid." };
  }
  const rateError = await checkCustomerActionIpRate(parsed.data.kind);
  if (rateError) {
    return { error: rateError };
  }
  const { data, error } = await adminRpc("customer_service_request", {
    p_qr_token: parsed.data.token,
    p_kind: parsed.data.kind,
    p_ip: await clientIp(),
  });
  return {
    error:
      (error
        ? publicError(error, "The request could not be sent.")
        : returnedActionError(data)) ?? null,
  };
}

export async function customerFeedback(input: {
  token: string;
  orderRef: string;
  rating: number;
  comment: string;
}): Promise<{ error: string | null }> {
  const parsed = customerFeedbackSchema.safeParse(input);
  if (!parsed.success) {
    return { error: "Choose a rating from 1 to 5." };
  }
  const rateError = await checkCustomerActionIpRate("customer_feedback");
  if (rateError) {
    return { error: rateError };
  }
  const { error } = await adminRpc("customer_feedback", {
    p_qr_token: parsed.data.token,
    p_order_ref: parsed.data.orderRef,
    p_rating: parsed.data.rating,
    p_comment: parsed.data.comment,
    p_ip: await clientIp(),
  });
  return {
    error: error ? publicError(error, "The rating could not be saved.") : null,
  };
}
