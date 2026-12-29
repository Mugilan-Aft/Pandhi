import { describe, expect, it } from "vitest";

import {
  captainCartStorageKey,
  clearAllRestaurantDrafts,
  clearCaptainCart,
  clearPosCart,
  loadOrderTabs,
  openOrderCount,
  orderTabsStorageKey,
  saveOrderTabs,
  loadActivePosContext,
  loadCaptainCart,
  loadPosCart,
  posCartStorageKey,
  saveActivePosContext,
  saveCaptainCart,
  savePosCart,
  type PersistedPosCart,
  type StorageLike,
} from "./cart-storage";

function createMemoryStorage(): StorageLike {
  const map = new Map<string, string>();
  return {
    getItem: (key) => map.get(key) ?? null,
    setItem: (key, value) => {
      map.set(key, value);
    },
    removeItem: (key) => {
      map.delete(key);
    },
  };
}

describe("pos cart localStorage helpers", () => {
  it("keys POS carts by restaurant and table", () => {
    expect(posCartStorageKey("rest-1", "dine_in", "table-h1")).toBe(
      "pos:cart:rest-1:table:table-h1",
    );
    expect(posCartStorageKey("rest-1", "dine_in", null)).toBe(
      "pos:cart:rest-1:table:none",
    );
    expect(posCartStorageKey("rest-1", "takeaway", "table-h1")).toBe(
      "pos:cart:rest-1:order:takeaway",
    );
    expect(captainCartStorageKey("rest-1", "table-h1")).toBe(
      "captain:cart:rest-1:table-h1",
    );
  });

  it("saves, restores, and clears the active POS cart per restaurant and table", () => {
    const store = createMemoryStorage();
    const cart: PersistedPosCart = {
      orderType: "dine_in",
      tableId: "table-h1",
      lines: [
        {
          key: "line-1",
          variantId: "var-1",
          addonIds: [],
          qty: 2,
          note: "extra crisp",
          label: "Masala dosa, Regular",
          itemName: "Masala dosa",
          variantName: "Regular",
          imageUrl: null,
        },
      ],
      discountIds: ["disc-1"],
      orderNote: "No onion",
      customer: null,
    };

    savePosCart("rest-1", cart, store);
    saveActivePosContext(
      "rest-1",
      { orderType: "dine_in", tableId: "table-h1" },
      store,
    );

    expect(loadActivePosContext("rest-1", store)).toEqual({
      orderType: "dine_in",
      tableId: "table-h1",
    });
    expect(loadPosCart("rest-1", "dine_in", "table-h1", store)).toEqual(cart);
    expect(loadPosCart("rest-2", "dine_in", "table-h1", store)).toBeNull();
    expect(loadPosCart("rest-1", "dine_in", "table-h2", store)).toBeNull();

    clearPosCart("rest-1", "dine_in", "table-h1", store);
    expect(loadPosCart("rest-1", "dine_in", "table-h1", store)).toBeNull();
  });

  it("ignores corrupted JSON safely and removes storage when cart becomes empty", () => {
    const store = createMemoryStorage();
    store.setItem(posCartStorageKey("rest-1", "dine_in", "t1"), "{bad-json");
    expect(loadPosCart("rest-1", "dine_in", "t1", store)).toBeNull();

    savePosCart(
      "rest-1",
      {
        orderType: "dine_in",
        tableId: "t1",
        lines: [],
        discountIds: [],
        orderNote: "",
        customer: null,
      },
      store,
    );
    expect(
      store.getItem(posCartStorageKey("rest-1", "dine_in", "t1")),
    ).toBeNull();
  });

  it("saves, restores, and clears Captain drafts keyed by restaurant and table", () => {
    const store = createMemoryStorage();
    saveCaptainCart(
      "rest-1",
      "t2",
      {
        draft: [
          {
            key: "d1",
            variantId: "v1",
            addonIds: [],
            qty: 1,
            note: "less spicy",
            label: "Biryani",
          },
        ],
        orderNote: "VIP",
      },
      store,
    );
    expect(loadCaptainCart("rest-1", "t2", store)?.draft).toHaveLength(1);
    clearCaptainCart("rest-1", "t2", store);
    expect(loadCaptainCart("rest-1", "t2", store)).toBeNull();
  });

  it("clears all restaurant cart drafts from localStorage and sessionStorage without touching unrelated keys", () => {
    function makeFullStore(): StorageLike &
      Pick<Storage, "length" | "key" | "removeItem"> {
      const map = new Map<string, string>();
      return {
        get length() {
          return map.size;
        },
        key: (index) => Array.from(map.keys())[index] ?? null,
        getItem: (key) => map.get(key) ?? null,
        setItem: (key, value) => {
          map.set(key, value);
        },
        removeItem: (key) => {
          map.delete(key);
        },
      };
    }
    const local = makeFullStore();
    const session = makeFullStore();
    local.setItem(posCartStorageKey("rest-1", "dine_in", "t1"), "{}");
    local.setItem("pos:active:rest-1", "{}");
    local.setItem(captainCartStorageKey("rest-1", "t2"), "{}");
    local.setItem("unrelated-key", "keep-me");
    session.setItem("pos:cart:rest-1:table:t3", "{}");
    session.setItem("other-session-key", "keep-me");

    clearAllRestaurantDrafts(local, session);

    expect(
      local.getItem(posCartStorageKey("rest-1", "dine_in", "t1")),
    ).toBeNull();
    expect(local.getItem("pos:active:rest-1")).toBeNull();
    expect(local.getItem(captainCartStorageKey("rest-1", "t2"))).toBeNull();
    expect(local.getItem("unrelated-key")).toBe("keep-me");
    expect(session.getItem("pos:cart:rest-1:table:t3")).toBeNull();
    expect(session.getItem("other-session-key")).toBe("keep-me");
  });
});

describe("order tab storage", () => {
  const tabs = {
    tabs: [
      {
        id: "t1",
        number: 1,
        lines: [{ key: "a", variantId: "v1", addonIds: [], qty: 2, note: "" }],
        discountIds: [],
        orderNote: "",
        customer: null,
        view: { categoryId: "mains", search: "", scrollTop: 120 },
        label: null,
        savedBill: null,
      },
    ],
    activeId: "t1",
  };

  it("keys tabs by restaurant and cashier", () => {
    expect(orderTabsStorageKey("rest-1", "staff-9")).toBe(
      "pos:tabs:rest-1:staff-9",
    );
  });

  it("saves, loads and keeps cashiers apart", () => {
    const store = createMemoryStorage();
    saveOrderTabs("rest-1", "staff-9", tabs, store);
    expect(loadOrderTabs("rest-1", "staff-9", store)).toEqual(tabs);
    expect(loadOrderTabs("rest-1", "staff-2", store)).toBeNull();
  });

  it("counts this cashier's open orders, and keeps them after a sign-out", () => {
    const map = new Map<string, string>();
    const store = {
      get length() {
        return map.size;
      },
      key: (index: number) => [...map.keys()][index] ?? null,
      getItem: (key: string) => map.get(key) ?? null,
      setItem: (key: string, value: string) => {
        map.set(key, value);
      },
      removeItem: (key: string) => {
        map.delete(key);
      },
    };
    expect(openOrderCount("rest-1", "staff-9", store)).toBe(0);
    saveOrderTabs("rest-1", "staff-9", tabs, store);
    expect(openOrderCount("rest-1", "staff-9", store)).toBe(1);
    // Another cashier neither sees nor loses them.
    expect(openOrderCount("rest-1", "staff-2", store)).toBe(0);
    clearAllRestaurantDrafts(store, store);
    expect(loadOrderTabs("rest-1", "staff-9", store)).toEqual(tabs);
  });
});
