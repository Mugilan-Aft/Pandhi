import { getPool } from "@/lib/db";
import { allowOrder, allowServiceRequest } from "@/lib/rate-limit";
import { cleanTableCode, cleanToken, loadPublicMenu } from "@/lib/public-menu";
import type { PlacedOrder } from "@/lib/types";

const uuid =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

const PRICES_CHANGED =
  "Prices changed. Please check your order and place it again.";

export type OrderRequestLine = {
  variantId: string;
  qty: number;
  addonIds?: string[];
  /** The price of one, with add-ons, as the phone showed it. */
  seenUnitPaise?: number;
};

type ViewJson = {
  error?: string;
  code?: string;
  orderRef?: string;
  billNo?: string;
  state?: string;
  billRequested?: boolean;
  totalPaise?: number;
  lines?: { name?: string; qty?: number; lineTotalPaise?: number }[];
};

type ServiceJson = {
  error?: string;
  ok?: boolean;
  kind?: string;
};

export async function placePublicOrder(input: {
  tableCode: string;
  token: string;
  lines: OrderRequestLine[];
  ip: string;
}): Promise<{
  order: PlacedOrder | null;
  error: string | null;
  /** The menu changed: the phone loads the new prices and asks again. */
  pricesChanged?: boolean;
}> {
  const code = cleanTableCode(input.tableCode);
  const token = cleanToken(input.token);
  if (!code || !token) {
    return { order: null, error: "This QR is not for ordering — please ask staff." };
  }
  if (!allowOrder(`ip:${input.ip}`) || !allowOrder(`table:${token}`)) {
    return { order: null, error: "Please wait a moment and try again." };
  }
  const menu = await loadPublicMenu(code, token);
  if (!menu.ok) {
    return { order: null, error: "This QR is not for ordering — please ask staff." };
  }
  if (menu.menu.items.length === 0) {
    return { order: null, error: "Menu is being updated — please ask staff." };
  }
  if (input.lines.length < 1 || input.lines.length > 20) {
    return { order: null, error: "Add at least one dish." };
  }
  const byVariant = new Map(
    menu.menu.items.filter((item) => item.available).map((item) => [item.variantId, item]),
  );
  const payload: {
    variant_id: string;
    addon_ids: string[];
    qty: number;
    seen_unit_paise?: number;
  }[] = [];
  for (const line of input.lines) {
    if (!uuid.test(line.variantId) || !Number.isInteger(line.qty) || line.qty < 1 || line.qty > 20) {
      return { order: null, error: "Check the dishes and try again." };
    }
    const item = byVariant.get(line.variantId);
    if (!item) {
      return {
        order: null,
        error: "Something on the menu just changed. Please refresh and try again.",
      };
    }
    const addonIds = Array.isArray(line.addonIds) ? line.addonIds : [];
    if (!addonsFit(item.addons, addonIds)) {
      return { order: null, error: "Check the dishes and try again." };
    }
    payload.push({
      variant_id: line.variantId,
      addon_ids: addonIds,
      qty: line.qty,
      ...(line.seenUnitPaise === undefined
        ? {}
        : { seen_unit_paise: line.seenUnitPaise }),
    });
  }
  try {
    const result = await getPool().query<{ place_customer_order: ViewJson }>(
      `select app.place_customer_order($1, $2::jsonb, $3) as place_customer_order`,
      [token, JSON.stringify(payload), input.ip.slice(0, 64)],
    );
    const view = result.rows[0]?.place_customer_order;
    if (view?.code === "prices_changed") {
      return { order: null, error: PRICES_CHANGED, pricesChanged: true };
    }
    if (view && typeof view.error === "string") {
      return {
        order: null,
        error: view.error.includes("Too many")
          ? "Please wait a moment and try again."
          : "The order could not be placed. Please ask staff.",
      };
    }
    const order = readOrder(view);
    if (!order) {
      return { order: null, error: "The order could not be placed. Please ask staff." };
    }
    return { order, error: null };
  } catch (error) {
    const message = error instanceof Error ? error.message : "";
    if (message.includes("Too many")) {
      return { order: null, error: "Please wait a moment and try again." };
    }
    if (message.includes("not available") || message.includes("not found")) {
      return {
        order: null,
        error: "Something on the menu just changed. Please refresh and try again.",
      };
    }
    return { order: null, error: "The order could not be placed. Please ask staff." };
  }
}

export async function readPublicOrder(input: {
  tableCode: string;
  token: string;
  orderRef: string;
}): Promise<PlacedOrder | null> {
  const code = cleanTableCode(input.tableCode);
  const token = cleanToken(input.token);
  if (!code || !token || !/^[0-9a-f]{32}$/.test(input.orderRef)) {
    return null;
  }
  const menu = await loadPublicMenu(code, token);
  if (!menu.ok) {
    return null;
  }
  const result = await getPool().query<{ customer_order_status: ViewJson | null }>(
    `select app.customer_order_status($1, $2) as customer_order_status`,
    [token, input.orderRef],
  );
  return readOrder(result.rows[0]?.customer_order_status ?? null);
}

/** Calls the same app.customer_service_request RPC the main customer app uses. */
export async function requestPublicBill(input: {
  tableCode: string;
  token: string;
  ip: string;
}): Promise<{ ok: boolean; error: string | null }> {
  const code = cleanTableCode(input.tableCode);
  const token = cleanToken(input.token);
  if (!code || !token) {
    return { ok: false, error: "This QR is not for ordering — please ask staff." };
  }
  if (
    !allowServiceRequest(`ip:${input.ip}`) ||
    !allowServiceRequest(`table:${token}`)
  ) {
    return { ok: false, error: "Please wait a moment and try again." };
  }
  const menu = await loadPublicMenu(code, token);
  if (!menu.ok) {
    return { ok: false, error: "This QR is not for ordering — please ask staff." };
  }
  try {
    const result = await getPool().query<{
      customer_service_request: ServiceJson;
    }>(
      `select app.customer_service_request($1, 'request_bill', $2) as customer_service_request`,
      [token, input.ip.slice(0, 64)],
    );
    const view = result.rows[0]?.customer_service_request;
    if (view && typeof view.error === "string") {
      if (view.error.includes("already been notified")) {
        return { ok: true, error: null };
      }
      if (view.error.includes("no open bill")) {
        return {
          ok: false,
          error: "Place an order first, then request the bill.",
        };
      }
      return {
        ok: false,
        error: "The bill request could not be sent. Please ask staff.",
      };
    }
    if (!view?.ok) {
      return {
        ok: false,
        error: "The bill request could not be sent. Please ask staff.",
      };
    }
    return { ok: true, error: null };
  } catch (error) {
    const message = error instanceof Error ? error.message : "";
    if (message.includes("no open bill") || message.includes("P0002")) {
      return {
        ok: false,
        error: "Place an order first, then request the bill.",
      };
    }
    if (message.includes("Too many") || message.includes("already been notified")) {
      return { ok: true, error: null };
    }
    return {
      ok: false,
      error: "The bill request could not be sent. Please ask staff.",
    };
  }
}

function addonsFit(
  addons: { id: string; groupName: string; minSelect: number; maxSelect: number }[],
  chosen: string[],
): boolean {
  if (chosen.some((id) => !addons.some((addon) => addon.id === id))) {
    return false;
  }
  const groups = new Map<string, typeof addons>();
  for (const addon of addons) {
    const list = groups.get(addon.groupName) ?? [];
    list.push(addon);
    groups.set(addon.groupName, list);
  }
  for (const group of groups.values()) {
    const count = group.filter((addon) => chosen.includes(addon.id)).length;
    const min = group[0]?.minSelect ?? 0;
    const max = group[0]?.maxSelect ?? 0;
    if (count < min || count > max) {
      return false;
    }
  }
  return true;
}

function readOrder(view: ViewJson | null | undefined): PlacedOrder | null {
  if (!view || typeof view.orderRef !== "string" || typeof view.totalPaise !== "number") {
    return null;
  }
  const lines = Array.isArray(view.lines)
    ? view.lines.flatMap((line) =>
        typeof line.name === "string" &&
        typeof line.qty === "number" &&
        typeof line.lineTotalPaise === "number"
          ? [{ name: line.name, qty: line.qty, lineTotalPaise: line.lineTotalPaise }]
          : [],
      )
    : [];
  return {
    orderRef: view.orderRef,
    billNo: typeof view.billNo === "string" ? view.billNo : null,
    state: typeof view.state === "string" ? view.state : "received",
    billRequested: view.billRequested === true,
    totalPaise: view.totalPaise,
    lines,
  };
}

