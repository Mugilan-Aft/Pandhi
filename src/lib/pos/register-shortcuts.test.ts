import { describe, expect, it } from "vitest";

import {
  registerShortcut,
  type ShortcutKey,
  type ShortcutState,
} from "./register-shortcuts";

const idle: ShortcutState = {
  requestOpen: false,
  draftOpen: false,
  discountOpen: false,
  overlayOpen: false,
  checkoutStep: null,
  isOffline: false,
  canPay: true,
  savedBillOpen: false,
  linesCount: 2,
  paymentsCount: 0,
  heldOpen: false,
  doneOpen: false,
  hasSearchText: false,
};

function key(over: Partial<ShortcutKey>): ShortcutKey {
  return {
    key: "x",
    altKey: false,
    ctrlKey: false,
    metaKey: false,
    repeat: false,
    defaultPrevented: false,
    typing: false,
    inButton: false,
    inCheckoutBack: false,
    inSearch: false,
    ...over,
  };
}

describe("registerShortcut", () => {
  it("ignores keydown events with no key (IME / synthetic)", () => {
    expect(
      registerShortcut(key({ key: undefined as unknown as string }), idle),
    ).toBe("none");
    expect(registerShortcut(key({ key: "" }), idle)).toBe("none");
  });

  it("F2 opens a new order tab, even offline", () => {
    expect(registerShortcut(key({ key: "F2" }), idle)).toBe("newTab");
    expect(
      registerShortcut(key({ key: "F2" }), { ...idle, isOffline: true }),
    ).toBe("newTab");
  });

  it("Alt+W closes the active tab, but not over a popup", () => {
    expect(registerShortcut(key({ key: "w", altKey: true }), idle)).toBe(
      "closeTab",
    );
    expect(registerShortcut(key({ key: "W", altKey: true }), idle)).toBe(
      "closeTab",
    );
    expect(
      registerShortcut(key({ key: "w", altKey: true }), {
        ...idle,
        overlayOpen: true,
      }),
    ).not.toBe("closeTab");
    // Ctrl+W stays with the browser.
    expect(registerShortcut(key({ key: "w", ctrlKey: true }), idle)).not.toBe(
      "closeTab",
    );
  });

  it("Alt+1 to Alt+8 switch order tabs", () => {
    expect(registerShortcut(key({ key: "1", altKey: true }), idle)).toBe(
      "switchTab:1",
    );
    expect(
      registerShortcut(key({ key: "8", altKey: true, typing: true }), idle),
    ).toBe("switchTab:8");
    expect(registerShortcut(key({ key: "9", altKey: true }), idle)).toBe(
      "none",
    );
    expect(
      registerShortcut(key({ key: "2", altKey: true }), {
        ...idle,
        overlayOpen: true,
      }),
    ).toBe("none");
  });

  it("F4 and Alt+D open discounts", () => {
    expect(registerShortcut(key({ key: "F4" }), idle)).toBe("discounts");
    expect(registerShortcut(key({ key: "d", altKey: true }), idle)).toBe(
      "discounts",
    );
  });

  it("Enter continues to checkout, or asks for an item", () => {
    expect(registerShortcut(key({ key: "Enter" }), idle)).toBe("openCheckout");
    expect(
      registerShortcut(key({ key: "Enter" }), {
        ...idle,
        canPay: false,
        linesCount: 0,
      }),
    ).toBe("needItem");
    expect(
      registerShortcut(key({ key: "Enter" }), { ...idle, canPay: false }),
    ).toBe("swallow");
    expect(
      registerShortcut(key({ key: "Enter" }), { ...idle, isOffline: true }),
    ).toBe("payOffline");
    expect(
      registerShortcut(key({ key: "Enter" }), {
        ...idle,
        canPay: true,
        savedBillOpen: true,
        linesCount: 0,
      }),
    ).toBe("settleOpenBill");
    // Search with text still adds; empty search continues.
    expect(
      registerShortcut(key({ key: "Enter", inSearch: true }), {
        ...idle,
        hasSearchText: true,
      }),
    ).toBe("addFirstMatch");
    expect(
      registerShortcut(key({ key: "Enter", inSearch: true }), {
        ...idle,
        hasSearchText: false,
      }),
    ).toBe("openCheckout");
    // Alt+P still continues; F8 no longer does.
    expect(registerShortcut(key({ key: "p", altKey: true }), idle)).toBe(
      "openCheckout",
    );
    expect(registerShortcut(key({ key: "F8" }), idle)).toBe("none");
  });

  it("Escape closes the discount request first, then every overlay", () => {
    expect(
      registerShortcut(key({ key: "Escape" }), { ...idle, requestOpen: true }),
    ).toBe("closeRequest");
    expect(
      registerShortcut(key({ key: "Escape" }), { ...idle, overlayOpen: true }),
    ).toBe("closeOverlays");
    expect(registerShortcut(key({ key: "Escape" }), idle)).toBe("none");
    expect(
      registerShortcut(key({ key: "Escape", defaultPrevented: true }), {
        ...idle,
        overlayOpen: true,
      }),
    ).toBe("none");
  });

  it("Enter confirms the open step", () => {
    expect(
      registerShortcut(key({ key: "Enter" }), { ...idle, requestOpen: true }),
    ).toBe("sendRequest");
    // Cancel keeps its own Enter.
    expect(
      registerShortcut(key({ key: "Enter", inButton: true }), {
        ...idle,
        requestOpen: true,
      }),
    ).toBe("none");
    expect(
      registerShortcut(key({ key: "Enter" }), { ...idle, draftOpen: true }),
    ).toBe("confirmDraft");
    expect(
      registerShortcut(key({ key: "Enter" }), {
        ...idle,
        checkoutStep: "review",
      }),
    ).toBe("proceed");
    expect(
      registerShortcut(key({ key: "Enter", inButton: true }), {
        ...idle,
        checkoutStep: "review",
      }),
    ).toBe("none");
    expect(
      registerShortcut(key({ key: "Enter" }), { ...idle, checkoutStep: "pay" }),
    ).toBe("startCash");
    expect(
      registerShortcut(key({ key: "Enter" }), {
        ...idle,
        checkoutStep: "pay",
        paymentsCount: 1,
      }),
    ).toBe("pay");
    expect(
      registerShortcut(key({ key: "Enter", repeat: true }), {
        ...idle,
        checkoutStep: "pay",
        paymentsCount: 1,
      }),
    ).toBe("swallow");
    expect(
      registerShortcut(key({ key: "Enter", inSearch: true }), {
        ...idle,
        hasSearchText: true,
      }),
    ).toBe("addFirstMatch");
    expect(registerShortcut(key({ key: "Enter", inSearch: true }), idle)).toBe(
      "openCheckout",
    );
  });

  it("/ and Ctrl+K focus search, but not while typing", () => {
    expect(registerShortcut(key({ key: "/" }), idle)).toBe("focusSearch");
    expect(registerShortcut(key({ key: "k", ctrlKey: true }), idle)).toBe(
      "focusSearch",
    );
    expect(registerShortcut(key({ key: "/", typing: true }), idle)).toBe(
      "none",
    );
  });

  it("Enter or N on Order complete starts the next order", () => {
    const done = { ...idle, doneOpen: true, overlayOpen: true };
    expect(registerShortcut(key({ key: "Enter" }), done)).toBe("newOrder");
    expect(registerShortcut(key({ key: "n" }), done)).toBe("newOrder");
    expect(registerShortcut(key({ key: "Enter", inButton: true }), done)).toBe(
      "none",
    );
  });

  it("R on Order complete reprints the bill", () => {
    const done = { ...idle, doneOpen: true, overlayOpen: true };
    expect(registerShortcut(key({ key: "r" }), done)).toBe("reprint");
    expect(registerShortcut(key({ key: "R" }), done)).toBe("reprint");
  });

  it("Esc in the search box clears the search, if there is one", () => {
    expect(
      registerShortcut(key({ key: "Escape", inSearch: true, typing: true }), {
        ...idle,
        hasSearchText: true,
      }),
    ).toBe("clearSearch");
    expect(
      registerShortcut(
        key({ key: "Escape", inSearch: true, typing: true }),
        idle,
      ),
    ).toBe("none");
    // An open popup still closes first.
    expect(
      registerShortcut(key({ key: "Escape", inSearch: true }), {
        ...idle,
        hasSearchText: true,
        overlayOpen: true,
      }),
    ).toBe("closeOverlays");
  });

  it("Arrow down from the search box moves into the card grid", () => {
    expect(
      registerShortcut(
        key({ key: "ArrowDown", inSearch: true, typing: true }),
        idle,
      ),
    ).toBe("enterGrid");
    expect(
      registerShortcut(key({ key: "ArrowDown", inSearch: true }), {
        ...idle,
        overlayOpen: true,
      }),
    ).toBe("none");
    expect(registerShortcut(key({ key: "ArrowDown" }), idle)).toBe("none");
  });
});
