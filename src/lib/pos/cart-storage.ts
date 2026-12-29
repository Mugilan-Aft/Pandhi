import type { OrderType } from "@/lib/billing/schema";
import type { CustomerCard } from "@/lib/customers/schema";
import { parseTabs, type TabLine, type TabsState } from "@/lib/pos/order-tabs";

export type PersistedCartLine = {
  key: string;
  variantId: string;
  addonIds: string[];
  qty: number;
  note: string;
  label: string;
  itemName: string;
  variantName: string;
  imageUrl: string | null;
};

export type PersistedPosCart = {
  orderType: OrderType;
  tableId: string | null;
  lines: PersistedCartLine[];
  discountIds: string[];
  orderNote: string;
  customer: CustomerCard | null;
};

export type PersistedPosContext = {
  orderType: OrderType;
  tableId: string | null;
};

export type PersistedCaptainLine = {
  key: string;
  variantId: string;
  addonIds: string[];
  qty: number;
  note: string;
  label: string;
};

export type PersistedCaptainCart = {
  draft: PersistedCaptainLine[];
  orderNote: string;
};

export type StorageLike = Pick<Storage, "getItem" | "setItem" | "removeItem">;

function resolveStorage(storage?: StorageLike): StorageLike | null {
  if (storage) {
    return storage;
  }
  if (typeof window === "undefined") {
    return null;
  }
  try {
    return window.localStorage;
  } catch {
    return null;
  }
}

export function tableStorageKey(
  orderType: OrderType,
  tableId: string | null,
): string {
  if (orderType === "dine_in") {
    return tableId ? `table:${tableId}` : "table:none";
  }
  return `order:${orderType}`;
}

export function posCartStorageKey(
  restaurantId: string,
  orderType: OrderType,
  tableId: string | null,
): string {
  return `pos:cart:${restaurantId}:${tableStorageKey(orderType, tableId)}`;
}

export function posActiveContextKey(restaurantId: string): string {
  return `pos:active:${restaurantId}`;
}

export function captainCartStorageKey(
  restaurantId: string,
  tableId: string,
): string {
  return `captain:cart:${restaurantId}:${tableId}`;
}

function isCartEmpty(cart: PersistedPosCart): boolean {
  return (
    cart.lines.length === 0 &&
    cart.discountIds.length === 0 &&
    cart.orderNote.trim().length === 0 &&
    cart.customer === null
  );
}

function parseJson(raw: string | null): unknown {
  if (!raw) {
    return null;
  }
  try {
    return JSON.parse(raw) as unknown;
  } catch {
    return null;
  }
}

export function loadActivePosContext(
  restaurantId: string,
  storage?: StorageLike,
): PersistedPosContext | null {
  if (!restaurantId) {
    return null;
  }
  const store = resolveStorage(storage);
  if (!store) {
    return null;
  }
  try {
    const parsed = parseJson(store.getItem(posActiveContextKey(restaurantId)));
    if (!parsed || typeof parsed !== "object") {
      return null;
    }
    const record = parsed as Record<string, unknown>;
    if (typeof record.orderType !== "string") {
      return null;
    }
    return {
      orderType: record.orderType as OrderType,
      tableId: typeof record.tableId === "string" ? record.tableId : null,
    };
  } catch {
    return null;
  }
}

export function saveActivePosContext(
  restaurantId: string,
  context: PersistedPosContext,
  storage?: StorageLike,
): void {
  if (!restaurantId) {
    return;
  }
  const store = resolveStorage(storage);
  if (!store) {
    return;
  }
  try {
    store.setItem(posActiveContextKey(restaurantId), JSON.stringify(context));
  } catch {
    // Ignore storage quota or private browsing errors.
  }
}

export function loadPosCart(
  restaurantId: string,
  orderType: OrderType,
  tableId: string | null,
  storage?: StorageLike,
): PersistedPosCart | null {
  if (!restaurantId) {
    return null;
  }
  const store = resolveStorage(storage);
  if (!store) {
    return null;
  }
  try {
    const parsed = parseJson(
      store.getItem(posCartStorageKey(restaurantId, orderType, tableId)),
    );
    if (!parsed || typeof parsed !== "object") {
      return null;
    }
    const record = parsed as Record<string, unknown>;
    if (!Array.isArray(record.lines)) {
      return null;
    }
    const lines = record.lines.filter(
      (line): line is PersistedCartLine =>
        Boolean(line) &&
        typeof line === "object" &&
        typeof (line as PersistedCartLine).key === "string" &&
        typeof (line as PersistedCartLine).variantId === "string" &&
        Array.isArray((line as PersistedCartLine).addonIds) &&
        typeof (line as PersistedCartLine).qty === "number" &&
        (line as PersistedCartLine).qty > 0,
    );
    const discountIds = Array.isArray(record.discountIds)
      ? record.discountIds.filter((id): id is string => typeof id === "string")
      : [];
    const orderNote =
      typeof record.orderNote === "string" ? record.orderNote : "";
    const rawCustomer = record.customer;
    const customer =
      rawCustomer &&
      typeof rawCustomer === "object" &&
      typeof (rawCustomer as CustomerCard).id === "string" &&
      typeof (rawCustomer as CustomerCard).name === "string"
        ? (rawCustomer as CustomerCard)
        : null;
    const result: PersistedPosCart = {
      orderType:
        typeof record.orderType === "string"
          ? (record.orderType as OrderType)
          : orderType,
      tableId: typeof record.tableId === "string" ? record.tableId : tableId,
      lines,
      discountIds,
      orderNote,
      customer,
    };
    return isCartEmpty(result) ? null : result;
  } catch {
    return null;
  }
}

export function savePosCart(
  restaurantId: string,
  cart: PersistedPosCart,
  storage?: StorageLike,
): void {
  if (!restaurantId) {
    return;
  }
  const store = resolveStorage(storage);
  if (!store) {
    return;
  }
  const key = posCartStorageKey(restaurantId, cart.orderType, cart.tableId);
  try {
    if (isCartEmpty(cart)) {
      store.removeItem(key);
      return;
    }
    store.setItem(key, JSON.stringify(cart));
  } catch {
    // Ignore storage quota or private browsing errors.
  }
}

export function clearPosCart(
  restaurantId: string,
  orderType: OrderType,
  tableId: string | null,
  storage?: StorageLike,
): void {
  if (!restaurantId) {
    return;
  }
  const store = resolveStorage(storage);
  if (!store) {
    return;
  }
  try {
    store.removeItem(posCartStorageKey(restaurantId, orderType, tableId));
  } catch {
    // Ignore storage access errors.
  }
}

export function loadCaptainCart(
  restaurantId: string,
  tableId: string,
  storage?: StorageLike,
): PersistedCaptainCart | null {
  if (!restaurantId || !tableId) {
    return null;
  }
  const store = resolveStorage(storage);
  if (!store) {
    return null;
  }
  try {
    const parsed = parseJson(
      store.getItem(captainCartStorageKey(restaurantId, tableId)),
    );
    if (!parsed || typeof parsed !== "object") {
      return null;
    }
    const record = parsed as Record<string, unknown>;
    const draft = Array.isArray(record.draft)
      ? record.draft.filter(
          (line): line is PersistedCaptainLine =>
            Boolean(line) &&
            typeof line === "object" &&
            typeof (line as PersistedCaptainLine).key === "string" &&
            typeof (line as PersistedCaptainLine).variantId === "string" &&
            typeof (line as PersistedCaptainLine).qty === "number" &&
            (line as PersistedCaptainLine).qty > 0,
        )
      : [];
    const orderNote =
      typeof record.orderNote === "string" ? record.orderNote : "";
    if (draft.length === 0 && orderNote.trim().length === 0) {
      return null;
    }
    return { draft, orderNote };
  } catch {
    return null;
  }
}

export function saveCaptainCart(
  restaurantId: string,
  tableId: string,
  cart: PersistedCaptainCart,
  storage?: StorageLike,
): void {
  if (!restaurantId || !tableId) {
    return;
  }
  const store = resolveStorage(storage);
  if (!store) {
    return;
  }
  const key = captainCartStorageKey(restaurantId, tableId);
  try {
    if (cart.draft.length === 0 && cart.orderNote.trim().length === 0) {
      store.removeItem(key);
      return;
    }
    store.setItem(key, JSON.stringify(cart));
  } catch {
    // Ignore storage access errors.
  }
}

export function clearCaptainCart(
  restaurantId: string,
  tableId: string,
  storage?: StorageLike,
): void {
  if (!restaurantId || !tableId) {
    return;
  }
  const store = resolveStorage(storage);
  if (!store) {
    return;
  }
  try {
    store.removeItem(captainCartStorageKey(restaurantId, tableId));
  } catch {
    // Ignore storage access errors.
  }
}

/**
 * Cleared on sign-out. Open-order tabs (pos:tabs:) are not: they belong to one
 * cashier, who finds them again after the next sign-in. A till changes
 * cashiers by signing out, and that must not lose a sale in progress.
 */
const DRAFT_KEY_PREFIXES = ["pos:cart:", "pos:active:", "captain:cart:"];

function stripDraftKeys(store: Pick<Storage, "length" | "key" | "removeItem">) {
  const keysToRemove: string[] = [];
  for (let i = 0; i < store.length; i += 1) {
    const key = store.key(i);
    if (key && DRAFT_KEY_PREFIXES.some((prefix) => key.startsWith(prefix))) {
      keysToRemove.push(key);
    }
  }
  for (const key of keysToRemove) {
    store.removeItem(key);
  }
}

/** Removes all persisted restaurant/table cart drafts from local and session storage. */
export function clearAllRestaurantDrafts(
  localStore?: Pick<Storage, "length" | "key" | "removeItem">,
  sessionStore?: Pick<Storage, "length" | "key" | "removeItem">,
): void {
  if (localStore) {
    try {
      stripDraftKeys(localStore);
    } catch {
      // Ignore storage access errors.
    }
  } else if (typeof window !== "undefined") {
    try {
      stripDraftKeys(window.localStorage);
    } catch {
      // Ignore storage access errors.
    }
  }

  if (sessionStore) {
    try {
      stripDraftKeys(sessionStore);
    } catch {
      // Ignore storage access errors.
    }
  } else if (typeof window !== "undefined") {
    try {
      stripDraftKeys(window.sessionStorage);
    } catch {
      // Ignore storage access errors.
    }
  }
}

/** Open-order tabs are kept per restaurant and cashier. */
export function orderTabsStorageKey(
  restaurantId: string,
  cashierId: string,
): string {
  return `pos:tabs:${restaurantId}:${cashierId}`;
}

export function loadOrderTabs<L extends TabLine, C>(
  restaurantId: string,
  cashierId: string,
  storage?: StorageLike,
): TabsState<L, C> | null {
  const store = resolveStorage(storage);
  if (!store || !restaurantId || !cashierId) {
    return null;
  }
  try {
    return parseTabs<L, C>(
      parseJson(store.getItem(orderTabsStorageKey(restaurantId, cashierId))),
    );
  } catch {
    return null;
  }
}

export function saveOrderTabs<L extends TabLine, C>(
  restaurantId: string,
  cashierId: string,
  state: TabsState<L, C>,
  storage?: StorageLike,
): void {
  const store = resolveStorage(storage);
  if (!store || !restaurantId || !cashierId) {
    return;
  }
  try {
    store.setItem(
      orderTabsStorageKey(restaurantId, cashierId),
      JSON.stringify(state),
    );
  } catch {
    // Ignore storage quota or private browsing errors.
  }
}

/** How many open orders with items this cashier has on this computer. */
export function openOrderCount(
  restaurantId: string,
  cashierId: string,
  storage?: StorageLike,
): number {
  const state = loadOrderTabs<TabLine, unknown>(
    restaurantId,
    cashierId,
    storage,
  );
  return (state?.tabs ?? []).filter((tab) => tab.lines.length > 0).length;
}
