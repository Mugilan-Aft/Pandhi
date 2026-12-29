/**
 * Browser-style workspace tabs on the POS, replacing Hold. Each tab is a
 * whole workspace: its own cart, note, discounts and customer, plus where
 * the cashier was in the catalog (category, search text, scroll position).
 * Order type and table are chosen at checkout. Pure functions, so the rules
 * are tested without a browser. No money is handled here.
 */

export const MAX_TABS = 8;

/** The fields every cart line has; the register stores more. */
export type TabLine = {
  key: string;
  variantId: string;
  addonIds: string[];
  qty: number;
  note: string;
};

/** Where the cashier was in the catalog on this tab. */
export type TabView = {
  /** Null: the register's first category. */
  categoryId: string | null;
  search: string;
  scrollTop: number;
};

/** Open table bill shown when the cart is empty (QR bill request / Open in POS). */
export type TabSavedBill = {
  id: string;
  billNo: string;
  totalPaise: number;
  lines: {
    key: string;
    itemName: string;
    variantName: string;
    qty: number;
    note: string;
    preTaxPaise: number;
    imageUrl: string | null;
  }[];
};

export type OrderTab<L, C> = {
  id: string;
  /** Shown as "Order N" until a customer is set. */
  number: number;
  lines: L[];
  discountIds: string[];
  orderNote: string;
  customer: C | null;
  view: TabView;
  /** Overrides the tab strip title (e.g. "Table T1"). */
  label: string | null;
  /** Existing open bill loaded into this tab. */
  savedBill: TabSavedBill | null;
};

export const EMPTY_VIEW: TabView = {
  categoryId: null,
  search: "",
  scrollTop: 0,
};

export type TabsState<L, C> = {
  tabs: OrderTab<L, C>[];
  activeId: string;
};

function emptyTab<L, C>(id: string, number: number): OrderTab<L, C> {
  return {
    id,
    number,
    lines: [],
    discountIds: [],
    orderNote: "",
    customer: null,
    view: EMPTY_VIEW,
    label: null,
    savedBill: null,
  };
}

export function initialTabs<L, C>(id: string): TabsState<L, C> {
  return { tabs: [emptyTab<L, C>(id, 1)], activeId: id };
}

export function activeTab<L, C>(state: TabsState<L, C>): OrderTab<L, C> {
  return (
    state.tabs.find((tab) => tab.id === state.activeId) ??
    (state.tabs[0] as OrderTab<L, C>)
  );
}

/** Items in a tab, counting quantity. */
export function tabItemCount(tab: { lines: readonly { qty: number }[] }) {
  return tab.lines.reduce((count, line) => count + line.qty, 0);
}

/** The tab's title: label, then customer name, otherwise "Order N". */
export function tabTitle(tab: {
  number: number;
  customer: { name?: string | null } | null;
  label?: string | null;
}): string {
  const label = tab.label?.trim();
  if (label) {
    return label;
  }
  const name = tab.customer?.name?.trim();
  return name ? name : `Order ${tab.number}`;
}

function lowestFreeNumber(tabs: readonly { number: number }[]): number {
  const used = new Set(tabs.map((tab) => tab.number));
  let number = 1;
  while (used.has(number)) {
    number += 1;
  }
  return number;
}

/** A new empty tab, made active. Does nothing at the limit. */
export function createTab<L, C>(
  state: TabsState<L, C>,
  id: string,
): TabsState<L, C> {
  if (state.tabs.length >= MAX_TABS) {
    return state;
  }
  return {
    tabs: [...state.tabs, emptyTab<L, C>(id, lowestFreeNumber(state.tabs))],
    activeId: id,
  };
}

/**
 * Adds an empty tab without stealing focus — used when a QR bill request
 * arrives while the cashier is mid-checkout on another order.
 */
export function createBackgroundTab<L, C>(
  state: TabsState<L, C>,
  id: string,
): TabsState<L, C> {
  if (state.tabs.length >= MAX_TABS) {
    return state;
  }
  return {
    tabs: [...state.tabs, emptyTab<L, C>(id, lowestFreeNumber(state.tabs))],
    activeId: state.activeId,
  };
}

/** Patch one tab by id (active or not). */
export function updateTab<L, C>(
  state: TabsState<L, C>,
  id: string,
  patch: Partial<Omit<OrderTab<L, C>, "id" | "number">>,
): TabsState<L, C> {
  return {
    ...state,
    tabs: state.tabs.map((tab) =>
      tab.id === id ? { ...tab, ...patch } : tab,
    ),
  };
}

export function switchTab<L, C>(
  state: TabsState<L, C>,
  id: string,
): TabsState<L, C> {
  if (id === state.activeId || !state.tabs.some((tab) => tab.id === id)) {
    return state;
  }
  return { ...state, activeId: id };
}

/**
 * Removes a tab. Closing the active one moves to its right neighbour (or
 * the left one at the end); closing the last tab leaves a fresh Order 1.
 */
export function closeTab<L, C>(
  state: TabsState<L, C>,
  id: string,
  freshId: string,
): TabsState<L, C> {
  const index = state.tabs.findIndex((tab) => tab.id === id);
  if (index < 0) {
    return state;
  }
  const tabs = state.tabs.filter((tab) => tab.id !== id);
  if (tabs.length === 0) {
    return initialTabs<L, C>(freshId);
  }
  const activeId =
    state.activeId === id
      ? (tabs[Math.min(index, tabs.length - 1)] as OrderTab<L, C>).id
      : state.activeId;
  return { tabs, activeId };
}

export function updateActive<L, C>(
  state: TabsState<L, C>,
  patch: Partial<Omit<OrderTab<L, C>, "id" | "number">>,
): TabsState<L, C> {
  return {
    ...state,
    tabs: state.tabs.map((tab) =>
      tab.id === state.activeId ? { ...tab, ...patch } : tab,
    ),
  };
}

/**
 * Closes every tab except one, which becomes active. Tabs with items are
 * closed too, so the caller confirms first when any of them has items.
 */
export function closeOtherTabs<L, C>(
  state: TabsState<L, C>,
  keepId: string,
): TabsState<L, C> {
  const keep = state.tabs.find((tab) => tab.id === keepId);
  if (!keep) {
    return state;
  }
  return { tabs: [keep], activeId: keep.id };
}

/** Tabs other than this one that still hold items. */
export function otherTabsWithItems<L extends { qty: number }, C>(
  state: TabsState<L, C>,
  keepId: string,
): OrderTab<L, C>[] {
  return state.tabs.filter((tab) => tab.id !== keepId && tabItemCount(tab) > 0);
}

/**
 * Empties a tab after its bill is paid; it keeps its number and where the
 * cashier was in the catalog. Other tabs are untouched.
 */
export function resetTab<L, C>(
  state: TabsState<L, C>,
  id: string,
): TabsState<L, C> {
  return {
    ...state,
    tabs: state.tabs.map((tab) =>
      tab.id === id
        ? { ...emptyTab<L, C>(tab.id, tab.number), view: tab.view }
        : tab,
    ),
  };
}

function parseView(value: unknown): TabView {
  if (!value || typeof value !== "object") {
    return EMPTY_VIEW;
  }
  const view = value as Record<string, unknown>;
  return {
    categoryId: typeof view.categoryId === "string" ? view.categoryId : null,
    search: typeof view.search === "string" ? view.search : "",
    scrollTop:
      typeof view.scrollTop === "number" && view.scrollTop > 0
        ? view.scrollTop
        : 0,
  };
}

function isLine(value: unknown): value is TabLine {
  if (!value || typeof value !== "object") {
    return false;
  }
  const line = value as TabLine;
  return (
    typeof line.key === "string" &&
    typeof line.variantId === "string" &&
    Array.isArray(line.addonIds) &&
    typeof line.qty === "number" &&
    line.qty > 0
  );
}

/** Validates stored tabs; null when the data is unusable. */
export function parseTabs<L extends TabLine, C>(
  value: unknown,
): TabsState<L, C> | null {
  if (!value || typeof value !== "object") {
    return null;
  }
  const record = value as { tabs?: unknown; activeId?: unknown };
  if (!Array.isArray(record.tabs) || record.tabs.length === 0) {
    return null;
  }
  const tabs: OrderTab<L, C>[] = [];
  for (const raw of record.tabs.slice(0, MAX_TABS)) {
    if (!raw || typeof raw !== "object") {
      return null;
    }
    const tab = raw as Record<string, unknown>;
    if (
      typeof tab.id !== "string" ||
      typeof tab.number !== "number" ||
      !Array.isArray(tab.lines)
    ) {
      return null;
    }
    tabs.push({
      id: tab.id,
      number: tab.number,
      lines: tab.lines.filter(isLine) as L[],
      discountIds: Array.isArray(tab.discountIds)
        ? tab.discountIds.filter((id): id is string => typeof id === "string")
        : [],
      orderNote: typeof tab.orderNote === "string" ? tab.orderNote : "",
      customer:
        tab.customer && typeof tab.customer === "object"
          ? (tab.customer as C)
          : null,
      view: parseView(tab.view),
      label: typeof tab.label === "string" ? tab.label : null,
      // Open bills are reloaded live; do not revive a stale snapshot from disk.
      savedBill: null,
    });
  }
  const activeId =
    typeof record.activeId === "string" &&
    tabs.some((tab) => tab.id === record.activeId)
      ? record.activeId
      : (tabs[0] as OrderTab<L, C>).id;
  return { tabs, activeId };
}
