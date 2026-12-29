import { describe, expect, it } from "vitest";

import {
  MAX_TABS,
  activeTab,
  closeOtherTabs,
  closeTab,
  createBackgroundTab,
  createTab,
  EMPTY_VIEW,
  initialTabs,
  otherTabsWithItems,
  parseTabs,
  resetTab,
  switchTab,
  tabItemCount,
  tabTitle,
  updateActive,
  updateTab,
  type TabLine,
  type TabsState,
} from "@/lib/pos/order-tabs";

type Customer = { id: string; name: string };
const line = (qty: number, variantId = "v1"): TabLine => ({
  key: `${variantId}-${qty}`,
  variantId,
  addonIds: [],
  qty,
  note: "",
});

function twoTabs(): TabsState<TabLine, Customer> {
  let state = initialTabs<TabLine, Customer>("t1");
  state = updateActive(state, { lines: [line(2), line(1, "v2")] });
  state = createTab(state, "t2");
  return state;
}

describe("order tabs", () => {
  it("starts with one empty Order 1", () => {
    const state = initialTabs<TabLine, Customer>("t1");
    expect(state.tabs).toHaveLength(1);
    expect(tabTitle(activeTab(state))).toBe("Order 1");
    expect(tabItemCount(activeTab(state))).toBe(0);
  });

  it("creates a new empty tab, makes it active, and numbers it next", () => {
    const state = twoTabs();
    expect(state.activeId).toBe("t2");
    expect(state.tabs.map(tabTitle)).toEqual(["Order 1", "Order 2"]);
    expect(state.tabs.map(tabItemCount)).toEqual([3, 0]);
  });

  it("stops at eight tabs", () => {
    let state = initialTabs<TabLine, Customer>("t1");
    for (let index = 2; index <= MAX_TABS + 2; index += 1) {
      state = createTab(state, `t${index}`);
    }
    expect(state.tabs).toHaveLength(MAX_TABS);
    expect(state.activeId).toBe(`t${MAX_TABS}`);
  });

  it("reuses the lowest free number", () => {
    let state = twoTabs();
    state = createTab(state, "t3");
    state = closeTab(state, "t2", "unused");
    state = createTab(state, "t4");
    expect(state.tabs.map((tab) => tab.number)).toEqual([1, 3, 2]);
  });

  it("keeps each tab's cart, note, discounts and customer apart", () => {
    let state = twoTabs();
    state = updateActive(state, {
      lines: [line(1, "v9")],
      orderNote: "no onion",
      discountIds: ["d1"],
      customer: { id: "c1", name: "Priya" },
    });
    state = switchTab(state, "t1");
    expect(activeTab(state).lines).toHaveLength(2);
    expect(activeTab(state).orderNote).toBe("");
    state = switchTab(state, "t2");
    expect(activeTab(state)).toMatchObject({
      orderNote: "no onion",
      discountIds: ["d1"],
      customer: { id: "c1" },
    });
  });

  it("ignores switching to a tab that does not exist", () => {
    const state = twoTabs();
    expect(switchTab(state, "nope")).toBe(state);
  });

  it("closing the active tab moves to its neighbour", () => {
    let state = twoTabs();
    state = createTab(state, "t3");
    state = switchTab(state, "t2");
    state = closeTab(state, "t2", "fresh");
    expect(state.tabs.map((tab) => tab.id)).toEqual(["t1", "t3"]);
    expect(state.activeId).toBe("t3");
  });

  it("closing the last tab leaves a fresh Order 1", () => {
    const state = closeTab(initialTabs<TabLine, Customer>("t1"), "t1", "fresh");
    expect(state.tabs).toEqual([
      {
        id: "fresh",
        number: 1,
        lines: [],
        discountIds: [],
        orderNote: "",
        customer: null,
        view: EMPTY_VIEW,
        label: null,
        savedBill: null,
      },
    ]);
    expect(state.activeId).toBe("fresh");
  });

  it("creates a background tab without stealing focus", () => {
    const state = createBackgroundTab(twoTabs(), "t3");
    expect(state.activeId).toBe("t2");
    expect(state.tabs.map((tab) => tab.id)).toEqual(["t1", "t2", "t3"]);
  });

  it("titles a tab from its label when set", () => {
    let state = initialTabs<TabLine, Customer>("t1");
    state = updateTab(state, "t1", { label: "Table T2" });
    expect(tabTitle(activeTab(state))).toBe("Table T2");
  });

  it("resets a paid tab to empty but keeps its number and place", () => {
    let state = switchTab(twoTabs(), "t1");
    state = updateActive(state, {
      view: { categoryId: "mains", search: "dosa", scrollTop: 240 },
    });
    const before = state.tabs[1];
    state = resetTab(state, "t1");
    expect(state.tabs[0]).toMatchObject({
      id: "t1",
      number: 1,
      lines: [],
      view: { categoryId: "mains", search: "dosa", scrollTop: 240 },
    });
    // Only the paid tab changes.
    expect(state.tabs[1]).toBe(before);
  });

  it("titles a tab with the customer's name once set", () => {
    let state = twoTabs();
    expect(tabTitle(activeTab(state))).toBe("Order 2");
    state = updateActive(state, { customer: { id: "c1", name: "  Priya " } });
    expect(tabTitle(activeTab(state))).toBe("Priya");
    state = updateActive(state, { customer: { id: "c2", name: " " } });
    expect(tabTitle(activeTab(state))).toBe("Order 2");
  });

  it("keeps each tab's category, search and scroll position", () => {
    let state = twoTabs();
    state = updateActive(state, {
      view: { categoryId: "drinks", search: "lime", scrollTop: 120 },
    });
    state = switchTab(state, "t1");
    expect(activeTab(state).view).toEqual(EMPTY_VIEW);
    state = switchTab(state, "t2");
    expect(activeTab(state).view).toEqual({
      categoryId: "drinks",
      search: "lime",
      scrollTop: 120,
    });
  });

  it("closes every other tab and lists which ones had items", () => {
    let state = twoTabs();
    state = createTab(state, "t3");
    expect(otherTabsWithItems(state, "t3").map((tab) => tab.id)).toEqual([
      "t1",
    ]);
    state = closeOtherTabs(state, "t2");
    expect(state.tabs.map((tab) => tab.id)).toEqual(["t2"]);
    expect(state.activeId).toBe("t2");
    expect(closeOtherTabs(state, "missing")).toBe(state);
  });

  it("counts items by quantity", () => {
    expect(tabItemCount({ lines: [line(2), line(3, "v2")] })).toBe(5);
  });

  it("round-trips through storage and rejects bad data", () => {
    const state = twoTabs();
    expect(parseTabs(JSON.parse(JSON.stringify(state)))).toEqual(state);
    expect(parseTabs(null)).toBeNull();
    expect(parseTabs({ tabs: [], activeId: "x" })).toBeNull();
    expect(
      parseTabs({
        tabs: [{ id: "a", number: 1, lines: "bad" }],
        activeId: "a",
      }),
    ).toBeNull();
    // Tabs saved before views existed load with an empty view.
    const old = JSON.parse(JSON.stringify(state));
    delete old.tabs[0].view;
    expect(parseTabs(old)?.tabs[0]?.view).toEqual(EMPTY_VIEW);
    // An unknown active id falls back to the first tab.
    expect(
      parseTabs({ ...JSON.parse(JSON.stringify(state)), activeId: "gone" })
        ?.activeId,
    ).toBe("t1");
  });
});
