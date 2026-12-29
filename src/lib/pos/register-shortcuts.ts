/**
 * Keyboard shortcuts for the register, as a pure decision so each binding
 * is testable without a browser. The register maps the returned action to
 * its side effect. Every action except `none` means "prevent the default".
 */
export type ShortcutKey = {
  key: string;
  altKey: boolean;
  ctrlKey: boolean;
  metaKey: boolean;
  repeat: boolean;
  /** An open dialog already handled this press (Escape). */
  defaultPrevented: boolean;
  /** Focus is in a text input or textarea. */
  typing: boolean;
  /** Focus is on a button or link, which keeps its own Enter. */
  inButton: boolean;
  /** Focus is on the checkout Back control. */
  inCheckoutBack: boolean;
  /** Focus is in the product search field. */
  inSearch: boolean;
};

export type ShortcutState = {
  /** The reason for a discount request is being written. */
  requestOpen: boolean;
  draftOpen: boolean;
  discountOpen: boolean;
  /** Any register overlay: item, discount, guest, held, floor, checkout, receipt. */
  overlayOpen: boolean;
  checkoutStep: "review" | "pay" | null;
  isOffline: boolean;
  canPay: boolean;
  /** The panel is showing an open bill that already has items, not a new cart. */
  savedBillOpen: boolean;
  linesCount: number;
  paymentsCount: number;
  heldOpen: boolean;
  /** The "Order complete" popup after a bill is paid. */
  doneOpen: boolean;
  /** The product search box has text in it. */
  hasSearchText: boolean;
};

export type ShortcutAction =
  | "none"
  | "swallow"
  | "closeRequest"
  | "closeOverlays"
  | "focusSearch"
  | "newTab"
  | "closeTab"
  | `switchTab:${number}`
  | "discounts"
  | "payOffline"
  | "startCash"
  | "openCheckout"
  | "settleOpenBill"
  | "needItem"
  | "sendRequest"
  | "confirmDraft"
  | "proceed"
  | "pay"
  | "addFirstMatch"
  | "newOrder"
  | "reprint"
  | "clearSearch"
  | "enterGrid";

export function registerShortcut(
  event: ShortcutKey,
  state: ShortcutState,
): ShortcutAction {
  // Some browsers fire keydown without a key (IME, autofill, synthetic events).
  if (typeof event.key !== "string" || event.key.length === 0) {
    return "none";
  }
  const key = event.key.toLowerCase();

  if (state.doneOpen && key === "r") {
    return "reprint";
  }
  if (state.doneOpen && (event.key === "Enter" || key === "n")) {
    // A focused button (Send link) keeps its own Enter.
    return event.inButton && event.key === "Enter" ? "none" : "newOrder";
  }

  if (event.key === "Escape") {
    if (event.defaultPrevented) {
      return "none";
    }
    if (state.requestOpen) {
      return "closeRequest";
    }
    if (state.overlayOpen) {
      return "closeOverlays";
    }
    return event.inSearch && state.hasSearchText ? "clearSearch" : "none";
  }

  if (event.key === "ArrowDown" && event.inSearch && !state.overlayOpen) {
    return "enterGrid";
  }

  if ((event.metaKey || event.ctrlKey) && key === "k") {
    return "focusSearch";
  }

  // Workspace tabs: F2 opens one, Alt+1..8 switch, Alt+W closes the active
  // one. Ctrl+T, Ctrl+W and Ctrl+Tab belong to the browser.
  if (event.key === "F2") {
    return "newTab";
  }
  if (event.altKey && key === "w" && !state.overlayOpen) {
    return "closeTab";
  }
  if (event.altKey && /^[1-8]$/.test(event.key) && !state.overlayOpen) {
    return `switchTab:${Number(event.key)}`;
  }

  if (event.key === "F4" || (event.altKey && key === "d")) {
    return "discounts";
  }

  // Alt+P still opens checkout; Continue itself is Enter (not F8).
  if (event.altKey && key === "p") {
    return continueAction(state);
  }

  if (event.key === "Enter") {
    if (state.requestOpen) {
      return event.inButton ? "none" : "sendRequest";
    }
    if (state.draftOpen) {
      return "confirmDraft";
    }
    if (state.discountOpen) {
      return "none";
    }
    if (state.checkoutStep) {
      // A held key must not run from one step into the next.
      if (event.repeat) {
        return "swallow";
      }
      if (state.checkoutStep === "review") {
        return event.inButton ? "none" : "proceed";
      }
      if (event.inCheckoutBack) {
        return "none";
      }
      return state.paymentsCount === 0 ? "startCash" : "pay";
    }
    // Search with text: Enter adds the first match (then clears the box).
    if (!state.heldOpen && event.inSearch && state.hasSearchText) {
      return "addFirstMatch";
    }
    // Empty search / focus elsewhere: Enter continues to checkout.
    if (state.heldOpen || state.overlayOpen) {
      return "none";
    }
    return continueAction(state);
  }

  if (event.typing && !event.altKey) {
    return "none";
  }
  if (event.key === "/" || (event.altKey && key === "s")) {
    return "focusSearch";
  }
  return "none";
}

/** Continue / settle — was F8; now Enter (and Alt+P). */
function continueAction(state: ShortcutState): ShortcutAction {
  if (state.isOffline) {
    return "payOffline";
  }
  if (state.checkoutStep === "pay") {
    return "startCash";
  }
  if (state.checkoutStep === "review") {
    return "swallow";
  }
  if (state.canPay) {
    return state.savedBillOpen ? "settleOpenBill" : "openCheckout";
  }
  return state.linesCount === 0 ? "needItem" : "swallow";
}
