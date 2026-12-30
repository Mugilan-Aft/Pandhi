"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { Dialog, DialogHeader } from "@astryxdesign/core/Dialog";
import { Icon } from "@astryxdesign/core/Icon";
import { Grid } from "@astryxdesign/core/Grid";
import { Selector } from "@astryxdesign/core/Selector";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { ToggleButton } from "@astryxdesign/core/ToggleButton";
import { Heading, Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import Link from "next/link";
import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
} from "react";
import { createPortal } from "react-dom";

import { type BillActorRole } from "@/app/(staff)/bill-controls";
import { usePosMenu } from "@/components/staff/pos-menu";
import { ChoiceButtons } from "@/components/staff/choice-buttons";
import { SendBillLink } from "@/app/(staff)/pos/send-bill-link";
import { FloorMap } from "@/app/(staff)/floor-map";
import type {
  FloorRoom,
  FloorTable,
  FloorVariant,
} from "@/app/(staff)/floor-map";
import {
  buildGroupedTableOptions,
  groupTablesByFloor,
} from "@/lib/floor/admin-schema";
import { useFloorLive } from "@/lib/floor/connection";
import {
  DEFAULT_NO_UTR_REASON,
  NO_UTR_OTHER,
  noUtrReasonText,
  noUtrReasons,
} from "@/lib/pos/no-utr-reason";
import { previewBill, settleBill } from "@/lib/billing/actions";
import type { OrderType, PaymentMethod } from "@/lib/billing/schema";
import { type CustomerCard } from "@/lib/customers/schema";
import { formatPaise, formatRupees, paiseInput } from "@/lib/money/format";
import { createClient } from "@/lib/db/client";
import { rupeesToPaise } from "@/lib/money/rupees";
import {
  attachOpenBillCustomer,
  findCustomer,
  loadPrintState,
  loadReceipt,
  paymentRemainder,
  placeRegister,
  recordBillPrint,
  requestDiscount,
  tenderResult,
  type Receipt,
} from "@/lib/pos/actions";
import { loadOrderTabs, saveOrderTabs } from "@/lib/pos/cart-storage";
import {
  activeTab,
  closeOtherTabs,
  closeTab,
  createBackgroundTab,
  createTab,
  initialTabs,
  MAX_TABS,
  otherTabsWithItems,
  switchTab,
  tabItemCount,
  tabTitle,
  updateActive,
  updateTab,
  type TabsState,
  type TabSavedBill,
  type TabView,
} from "@/lib/pos/order-tabs";
import { WorkspaceTabs } from "@/app/(staff)/pos/register-parts/workspace-tabs";
import {
  BillRequestOpener,
  type BillRequestOpen,
} from "@/app/(staff)/pos/bill-request-opener";
import { AlertDialog } from "@astryxdesign/core/AlertDialog";
import { defaultOrderType, pickTopDiscounts } from "@/lib/pos/register-helpers";
import { registerShortcut } from "@/lib/pos/register-shortcuts";
import {
  amountKeyFromEvent,
  applyAmountKey,
  isNumpadWithNumLockOff,
} from "@/lib/pos/amount-input";
import {
  addOrIncrement,
  filterCatalog,
  quantitiesByItem,
} from "@/lib/pos/catalog-nav";
import {
  checkoutKindOptions,
  completeBlockReason,
  orderFields,
  TABLE_BUTTON_LIMIT,
  planTenders,
  tenderMethodLabel,
  tenderProblemMessage,
  type CheckoutKind,
  type TenderMethod,
} from "@/lib/pos/checkout-plan";
import { confirmUpiPayment } from "@/lib/payments/actions";
import { phonepeStaticAdapter } from "@/lib/payments/adapters";
import { listKots, markKotPrinted } from "@/lib/kitchen/actions";
import { ArrivalKotPrinter } from "@/app/(staff)/pos/arrival-kot-printer";
import { PRINT_PAPER, requestPrint } from "@/lib/pos/print-bridge";
import { printOpenBills, type PrintState } from "@/lib/pos/print-before-pay";
import {
  isWrittenReason,
  PRINT_CHANGE_OTHER,
  printChangeReasons,
  printChangeReasonText,
} from "@/lib/pos/print-change-reason";
import {
  orderRefOf,
  requestNote,
  requestState,
} from "@/lib/pos/discount-requests";
import { useDiscountRequests } from "@/app/(staff)/pos/use-discount-requests";
import { loadBillForEdit, reviseOpenBill } from "@/lib/pos/bill-edit-actions";
import { EDIT_REASONS, editReasonText } from "@/lib/pos/bill-edit";
import { UnpaidBills } from "@/app/(staff)/pos/unpaid-bills";
import { slipsForSettlementPrint } from "@/lib/pos/arrival-kot";
import {
  runKotQueue,
  TILL_PRINTS_KOTS,
} from "@/lib/pos/kitchen-printer-client";
import { useBlockingWhile } from "@/lib/desktop/update-blockers";
import { printsKot } from "@/lib/pos/kot-print";
import { formatKotSlip, formatReceiptSlip } from "@/lib/pos/receipt-slip";
import { UpiQr } from "@/app/(staff)/pos/upi-qr";
import { PrintBill, type CashTender } from "@/app/(staff)/pos/print-bill";

import type {
  CartLine,
  Quote,
  SavedBill,
} from "@/app/(staff)/pos/register-parts/types";

import { RegisterCatalog } from "@/app/(staff)/pos/register-parts/catalog";
import { OrderPanel } from "@/app/(staff)/pos/register-parts/order-panel";
import { CustomerFields } from "@/app/(staff)/pos/register-parts/customer-fields";
import { CheckoutKeypad } from "@/app/(staff)/pos/register-parts/checkout-keypad";
import { customerFieldState } from "@/lib/customers/checkout-customer";

import "./print.css";
import { itemLabel, variantLabel } from "@/lib/menu/variant-label";
import { readQuote } from "@/lib/pos/read-quote";
import { AppDialog } from "@/components/staff/app-dialog";

export type RegisterCategory = { id: string; name: string };
export type RegisterAddon = { id: string; name: string };
export type RegisterGroup = {
  id: string;
  name: string;
  min: number;
  max: number;
  addons: RegisterAddon[];
};
export type RegisterVariant = { id: string; name: string };
export type RegisterItem = {
  id: string;
  name: string;
  categoryId: string | null;
  diet: string;
  imageUrl: string | null;
  available: boolean;
  low: boolean;
  fallbackPrice: number;
  priceByOrder: Partial<Record<OrderType, number>>;
  variants: RegisterVariant[];
  groups: RegisterGroup[];
};
export type RegisterOpenBill = {
  id: string;
  billNo: string;
  totalPaise: number;
};
export type RegisterDiscount = {
  id: string;
  name: string;
  requiresManager: boolean;
};

type CheckoutStep = "review" | "pay";

type PayRow = {
  method: PaymentMethod;
  amount: string;
  tender: string;
  reference: string;
  channelId: string | null;
  utrLast4: string;
  /** UPI without a UTR: the chosen reason, and the words for "Other". */
  noUtrChoice: string;
  noUtrOther: string;
};

export type RegisterChannel = {
  id: string;
  type: "upi_manual" | "phonepe_static" | "razorpay";
  label: string;
  vpa: string | null;
  payeeName: string;
};

/** An order being paid: one bill, or one for each counter. */
type SettlingBill = {
  id: string;
  billNo: string;
  totalPaise: number;
  bills: {
    id: string;
    billNo: string;
    totalPaise: number;
    /** Rev n: the payment is taken against this revision. */
    revisionNo?: number;
  }[];
  /** "checking" until the server says whether paper is still needed. */
  print: "checking" | "needed" | "printed" | "failed";
  /** The total changed after a print: the cashier says why. */
  needsReason: boolean;
  /** Already on the bill, so it is not linked twice. */
  customerId: string | null;
};

/** A bill whose UPI payment still waits for the merchant app. */
type PendingBill = { id: string; billNo: string; payments: OpenPayment[] };

type OpenPayment = {
  id: string;
  method: string;
  amount_paise: number;
  status: string;
  channel_label: string | null;
  vpa: string | null;
  payee_name: string | null;
};

/** The order as the server sees it now: total, paper and changes. */
function settlingFrom(
  state: PrintState,
  customerId: string | null,
): SettlingBill {
  const open = state.bills.filter((bill) => bill.status === "open");
  const first = open[0] ?? state.bills[0];
  return {
    id: first?.id ?? "",
    billNo: state.bills.map((bill) => bill.billNo).join(", "),
    totalPaise: state.totalPaise,
    bills: state.bills,
    print: state.needsPrint
      ? "needed"
      : state.printFailed
        ? "failed"
        : "printed",
    needsReason: state.needsReason,
    customerId,
  };
}

const emptyPayRow = (
  method: PaymentMethod,
  channelId: string | null = null,
): PayRow => ({
  method,
  amount: "",
  tender: "",
  reference: "",
  channelId,
  utrLast4: "",
  noUtrChoice: DEFAULT_NO_UTR_REASON,
  noUtrOther: "",
});

const orderLabel: Record<OrderType, string> = {
  dine_in: "Dine In",
  takeaway: "Take Away",
  delivery: "Delivery",
  aggregator: "Aggregator",
};

const methodLabel: Record<PaymentMethod, string> = {
  cash: "Cash",
  card: "Card",
  upi: "UPI",
  wallet: "Wallet",
  loyalty: "Loyalty",
  other: "Other",
};

const NO_TABLE = "none";

const quickCash = [
  { label: "₹500", paise: 50000 },
  { label: "₹1000", paise: 100000 },
];

export function Register({
  categories,
  items,
  enabledOrderTypes,
  openBills,
  settleBillId,
  openBillId,
  discounts,
  topDiscountIds = [],
  tables,
  rooms,
  floorVariants,
  terminalId,
  role,
  channels,
  hasOpenShift,
  whatsappOn,
  counterRooms = [],
  printCounterKot = true,
  cashierId,
}: {
  categories: RegisterCategory[];
  items: RegisterItem[];
  enabledOrderTypes: OrderType[];
  openBills: RegisterOpenBill[];
  settleBillId: string | null;
  /** A bill to show in the register (from "Open in POS" on a table). */
  openBillId: string | null;
  discounts: RegisterDiscount[];
  topDiscountIds?: string[];
  tables: FloorTable[];
  rooms: FloorRoom[];
  floorVariants: FloorVariant[];
  terminalId: string | null;
  role: BillActorRole;
  channels: RegisterChannel[];
  hasOpenShift: boolean;
  whatsappOn: boolean;
  /** Non-AC (counter service) rooms; bills there carry the room, no table. */
  counterRooms?: { id: string; name: string }[];
  /** Print the kitchen slips after a paid counter bill (Settings > Kitchen). */
  printCounterKot?: boolean;
  /** Open-order tabs are kept per cashier on this computer. */
  cashierId: string;
}) {
  const live = useFloorLive();
  // Discounts marked for approval: a cashier asks, the others apply them.
  const mustAsk = role === "cashier";
  const { requests: discountRequests, reload: reloadDiscountRequests } =
    useDiscountRequests(cashierId, mustAsk);
  const isOffline = live.isOffline;
  const restaurantId = live.restaurantId;
  const menu = usePosMenu();
  const localSearchRef = useRef<HTMLInputElement>(null);
  const searchRef = menu?.inputRef ?? localSearchRef;
  const cashReceivedRef = useRef<HTMLInputElement>(null);
  const cashAmountRef = useRef<HTMLInputElement>(null);
  const cashTenderTouched = useRef(false);
  const askInputRef = useRef<HTMLInputElement>(null);
  const wasDraftOpen = useRef(false);
  const [cartHydrated, setCartHydrated] = useState(false);
  const topDiscounts = useMemo(
    () => pickTopDiscounts(discounts, topDiscountIds, 3),
    [discounts, topDiscountIds],
  );
  const upiChannels = channels.filter((channel) => channel.type !== "razorpay");
  const defaultUpiChannelId =
    channels.find((channel) => channel.type === "upi_manual")?.id ??
    upiChannels[0]?.id ??
    null;
  const [requestedOrderType, setOrderType] = useState<OrderType>(() =>
    defaultOrderType(enabledOrderTypes),
  );
  // Dine-in (AC and Non-AC) and Takeaway are always available at checkout;
  // a type without its own price list uses the base prices.
  const orderType =
    requestedOrderType === "dine_in" ||
    requestedOrderType === "takeaway" ||
    enabledOrderTypes.includes(requestedOrderType)
      ? requestedOrderType
      : (enabledOrderTypes[0] ?? requestedOrderType);
  const nonAcRoomIds = new Set(
    rooms
      .filter((room) => room.serviceMode === "counter")
      .map((room) => room.id),
  );
  const acTables = tables.filter((table) => !nonAcRoomIds.has(table.floorId));
  const nonAcTables = tables.filter((table) => nonAcRoomIds.has(table.floorId));
  // The AC price shows before a table is picked: the first free one's room.
  const firstAcTableId =
    acTables.find((table) => table.status === "free")?.id ??
    acTables.find((table) => table.status === "reserved")?.id ??
    null;
  const [tableId, setTableId] = useState<string | null>(firstAcTableId);
  const [categoryId, setCategoryId] = useState(categories[0]?.id ?? "");
  const [searchFallback, setSearchFallback] = useState("");
  const search = menu?.claimed ? menu.query : searchFallback;
  function setSearch(value: string) {
    if (menu?.claimed) {
      menu.setQuery(value);
      return;
    }
    setSearchFallback(value);
  }
  const [lines, setLines] = useState<CartLine[]>([]);
  const [discountIds, setDiscountIds] = useState<string[]>([]);
  const [orderNote, setOrderNote] = useState("");
  const [quote, setQuote] = useState<Quote | null>(null);
  const [customer, setCustomer] = useState<CustomerCard | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const [draft, setDraft] = useState<{
    item: RegisterItem;
    variantId: string;
    addonIds: string[];
    note: string;
  } | null>(null);
  const [discountOpen, setDiscountOpen] = useState(false);
  const [moreDiscounts, setMoreDiscounts] = useState(false);
  const [guestOpen, setGuestOpen] = useState(false);
  // The discount a cashier is asking for, and why.
  const [askRule, setAskRule] = useState<RegisterDiscount | null>(null);
  const [askReason, setAskReason] = useState("");
  // Open-order tabs. The active tab's cart is the working state below
  // (lines, discounts, note, customer); `tabs` holds the snapshot.
  const [tabs, setTabs] = useState<TabsState<CartLine, CustomerCard>>(() =>
    initialTabs("tab-1"),
  );
  const [closingTabId, setClosingTabId] = useState<string | null>(null);
  const [closingOthersOf, setClosingOthersOf] = useState<string | null>(null);
  const [checkoutStep, setCheckoutStep] = useState<CheckoutStep | null>(null);
  // True on both steps, so going back keeps the payment entries.
  const checkoutOpen = checkoutStep !== null;
  // An update waits while a payment is open (docs/desktop-updates.md).
  useBlockingWhile("payment", checkoutOpen);
  const [quotedKey, setQuotedKey] = useState<string | null>(null);
  const [payments, setPayments] = useState<PayRow[]>([]);
  // Bills with UPI still to confirm, and every bill of that order.
  const [openBill, setOpenBill] = useState<{
    waiting: PendingBill[];
    billIds: string[];
  } | null>(null);
  const [settlingBill, setSettlingBill] = useState<SettlingBill | null>(null);
  const [shiftAlertOpen, setShiftAlertOpen] = useState(false);
  // A printed bill being revised before payment, same number and token:
  // its items are in the cart until the revision is saved or cancelled.
  const [editing, setEditing] = useState<{
    billId: string;
    billNo: string;
    revisionNo: number;
    totalPaise: number;
    orderType: typeof orderType;
    floorId: string | null;
    previousSaved: SavedBill | null;
    reasonCode: string | null;
    reasonOther: string;
  } | null>(null);
  // The new bill of a saved edit prints as soon as Settle knows it.
  const printAfterEdit = useRef<string | null>(null);
  // Why the last bill did not print. Payment goes on; the banner stays.
  const [printProblem, setPrintProblem] = useState<string | null>(null);
  // Why a bill changed after it was printed.
  const [changeChoice, setChangeChoice] = useState<string | null>(null);
  const [changeOther, setChangeOther] = useState("");
  function clearChangeReason() {
    setChangeChoice(null);
    setChangeOther("");
  }
  const [unpaidOpen, setUnpaidOpen] = useState(false);
  // One press at a time: state alone is too late for a quick second Enter.
  const working = useRef(false);
  const [seenAmount, setSeenAmount] = useState<Record<string, string>>({});
  const [confirmUtr, setConfirmUtr] = useState<Record<string, string>>({});
  const [remainder, setRemainder] = useState<number | null>(null);
  const [splitAmount, setSplitAmount] = useState<number | null>(null);
  const [changePaise, setChangePaise] = useState<number | null>(null);
  const [confirmReason, setConfirmReason] = useState<Record<string, string>>(
    {},
  );
  const [floorOpen, setFloorOpen] = useState(false);
  // The bills on paper: before payment, then again once they are paid.
  const [receipts, setReceipts] = useState<Receipt[]>([]);
  const [paidTotalPaise, setPaidTotalPaise] = useState<number | null>(null);
  // Cash taken at the till, for Order complete and a reprint.
  const [tillCash, setTillCash] = useState<CashTender | null>(null);
  const [nonAc, setNonAc] = useState(false);
  // The cashier must pick AC, Non-AC or Takeaway each time; none is chosen
  // for them.
  const [kindChosen, setKindChosen] = useState(false);
  // The AC table counts only once the cashier picked it, never by default.
  const [tableChosen, setTableChosen] = useState(false);
  // Which amount the keypad and keyboard type into, and Num Lock warning.
  const [activeAmount, setActiveAmount] = useState<{
    index: number;
    field: "tender" | "amount";
  }>({ index: 0, field: "tender" });
  const [numLockOff, setNumLockOff] = useState(false);
  // Checkout customer fields; a new customer is saved only on payment.
  const [customerName, setCustomerName] = useState("");
  const [customerPhone, setCustomerPhone] = useState("");
  const [shortPaise, setShortPaise] = useState<number | null>(null);
  const [receiptOpen, setReceiptOpen] = useState(false);
  const [isReprinting, setIsReprinting] = useState(false);
  const [reprintError, setReprintError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [billOpen, setBillOpen] = useState(true);
  const [draftNo, setDraftNo] = useState(1);
  const [savedBill, setSavedBill] = useState<SavedBill | null>(null);
  const [infoNotice, setInfoNotice] = useState<string | null>(null);
  const handledSettleBillId = useRef<string | null>(null);
  const handledBillRequests = useRef<Set<string>>(new Set());

  const visible = useMemo(
    () => filterCatalog(items, search, categoryId),
    [items, categoryId, search],
  );
  const itemByVariant = useMemo(
    () =>
      new Map(
        items.flatMap((item) =>
          item.variants.map((variant) => [variant.id, item.id] as const),
        ),
      ),
    [items],
  );
  // All tabs, with the active one taken from the working cart.
  const tabsView = updateActive(tabs, {
    lines,
    discountIds,
    orderNote,
    customer,
    savedBill,
    view: {
      categoryId,
      search,
      scrollTop: activeTab(tabs).view.scrollTop,
    },
  });
  const quantities = useMemo(
    () => quantitiesByItem(lines, itemByVariant),
    [lines, itemByVariant],
  );
  // While searching, Enter adds the first card that can be sold.
  const highlightedId =
    search.trim().length > 0
      ? (visible.find((item) => item.available && item.variants.length > 0)
          ?.id ?? null)
      : null;
  const [flash, setFlash] = useState<{ itemId: string; nonce: number } | null>(
    null,
  );

  const counterRoomId = counterRooms[0]?.id ?? null;
  // Non-AC needs no Non-AC room, and its table is optional.
  const checkoutKind: CheckoutKind =
    orderType === "dine_in" ? (nonAc ? "non_ac" : "ac") : "takeaway";
  const kindOptions = checkoutKindOptions();
  const placement = orderFields(checkoutKind, {
    tableId,
    tableFloorId: tables.find((table) => table.id === tableId)?.floorId ?? null,
    counterRoomId,
  });
  const payload = {
    tableId: orderType === "dine_in" ? placement.tableId : null,
    floorId: orderType === "dine_in" ? placement.floorId : null,
    serviceArea: orderType === "dine_in" ? placement.serviceArea : null,
    orderType,
    lines: lines.map((line) => ({
      variantId: line.variantId,
      addonIds: line.addonIds,
      qty: line.qty,
      note: line.note,
    })),
    customerId: customer?.id ?? null,
    terminalId,
    discountIds,
    orderNote,
  };

  // Everything the preview is priced from. A different key means the quote on
  // screen is still loading.
  const quoteKey = JSON.stringify([
    payload.lines.map((line) => [line.variantId, line.addonIds, line.qty]),
    editing?.orderType ?? orderType,
    editing ? editing.floorId : payload.floorId,
    discountIds,
    customer?.id ?? null,
  ]);

  const latest = useRef({
    visible,
    draft,
    checkoutStep,
    askRule,
    discountOpen,
    guestOpen,
    floorOpen,
    unpaidOpen,
    receiptOpen,
    openBill,
    canPay: false,
    savedBillOpen: false,
    canProceed: false,
    isOffline: false,
    linesCount: lines.length,
    paymentsCount: 0,
    openCheckout: () => {},
    settleOpenBill: () => {},
    proceed: () => {},
    confirm: () => {},
    sendRequest: () => {},
    pay: () => {},
    startCash: () => {},
    newTab: () => {},
    closeTab: () => {},
    switchTabNumber: (position: number) => {
      void position;
    },
    newOrder: () => {},
    reprint: () => {},
    chooseItem: (item: RegisterItem) => {
      void item;
    },
    clearSearch: () => {},
    hasSearchText: false,
  });
  latest.current.visible = visible;
  latest.current.draft = draft;
  latest.current.checkoutStep = checkoutStep;
  latest.current.askRule = askRule;
  latest.current.discountOpen = discountOpen;
  latest.current.guestOpen = guestOpen;
  latest.current.floorOpen = floorOpen;
  latest.current.unpaidOpen = unpaidOpen;
  latest.current.receiptOpen = receiptOpen;
  latest.current.openBill = openBill;
  latest.current.isOffline = isOffline;
  latest.current.linesCount = lines.length;
  latest.current.paymentsCount = payments.length;

  useEffect(() => {
    return menu?.claim();
  }, [menu?.claim]);

  useEffect(() => {
    menu?.setDefaultDensity("photo");
  }, [menu]);

  useEffect(() => {
    document.querySelector<HTMLInputElement>('input[type="search"]')?.focus();
  }, []);

  const hasCashPayment = payments.some((row) => row.method === "cash");

  useEffect(() => {
    if (checkoutStep === "pay" && hasCashPayment) {
      cashReceivedRef.current?.focus();
    }
  }, [checkoutStep, hasCashPayment]);

  useEffect(() => {
    if (wasDraftOpen.current && !draft) {
      searchRef.current?.focus();
    }
    wasDraftOpen.current = draft !== null;
  }, [draft]);

  // Restore this cashier's open-order tabs once per restaurant.
  useEffect(() => {
    if (!restaurantId) {
      return;
    }
    let cancelled = false;
    void Promise.resolve().then(() => {
      if (cancelled) {
        return;
      }
      const stored = loadOrderTabs<CartLine, CustomerCard>(
        restaurantId,
        cashierId,
      );
      if (stored) {
        const tab = activeTab(stored);
        setTabs(stored);
        setLines(tab.lines);
        setDiscountIds(tab.discountIds);
        setOrderNote(tab.orderNote);
        setCustomer(tab.customer);
        setSavedBill(tab.savedBill);
        restoreView(tab.view);
      }
      setCartHydrated(true);
    });
    return () => {
      cancelled = true;
    };
    // One restore per restaurant after mount.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [restaurantId]);

  // Store every tab, with the active one read from the working cart.
  useEffect(() => {
    if (!cartHydrated || !restaurantId || editing) {
      return;
    }
    saveOrderTabs(restaurantId, cashierId, tabsView);
    // tabsView is derived from the fields below on every render.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [
    cartHydrated,
    restaurantId,
    cashierId,
    tabs,
    lines,
    discountIds,
    orderNote,
    customer,
    savedBill,
    categoryId,
    search,
    editing,
  ]);

  useEffect(() => {
    if (lines.length === 0) {
      return;
    }
    if (isOffline) {
      return;
    }
    let cancelled = false;
    void previewBill({
      lines: payload.lines.map((line) => ({
        variantId: line.variantId,
        addonIds: line.addonIds,
        qty: line.qty,
      })),
      orderType: editing?.orderType ?? payload.orderType,
      discountIds: payload.discountIds,
      customerId: customer?.id ?? null,
      floorId: editing ? editing.floorId : payload.floorId,
    })
      .then((result) => {
        if (cancelled) {
          return;
        }
        setQuotedKey(quoteKey);
        if (result.error || !result.quote) {
          setMessage(result.error);
          setQuote(null);
          return;
        }
        setMessage((current) =>
          current?.startsWith("No internet") ? null : current,
        );
        setQuote(readQuote(result.quote));
      })
      .catch(() => {
        if (!cancelled) {
          setMessage("No internet. Could not refresh the bill quote.");
        }
      });
    return () => {
      cancelled = true;
    };
    // The preview follows the order fields and automatically retries when back online.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [
    lines,
    orderType,
    discountIds,
    tableId,
    payload.floorId,
    customer?.id,
    isOffline,
    live.retryTick,
  ]);

  useEffect(() => {
    const targetTotal = settlingBill?.totalPaise ?? quote?.total_paise ?? null;
    const clearRemainderState = () => {
      setRemainder(null);
      setSplitAmount(null);
      setChangePaise(null);
      setShortPaise(null);
    };
    if (!checkoutOpen || targetTotal === null) {
      void Promise.resolve().then(clearRemainderState);
      return;
    }
    const due = paymentDuePaise();
    if (due === null) {
      void Promise.resolve().then(clearRemainderState);
      return;
    }
    const duePaise = due;
    const billTotalPaise = targetTotal;
    const first = payments.length === 2 ? paymentFirstPaise() : null;
    const firstValid = first !== null && first > 0 && first < duePaise;
    let cancelled = false;

    async function updateRemainder() {
      if (payments.length === 2) {
        if (!firstValid || first === null) {
          setSplitAmount(null);
          setRemainder(duePaise);
          setChangePaise(null);
          return;
        }
        const second = await paymentRemainder(duePaise, [first]);
        if (cancelled) {
          return;
        }
        if (second.remainder === null) {
          setSplitAmount(null);
          setRemainder(null);
          setChangePaise(null);
          return;
        }
        setSplitAmount(second.remainder);
        const total = await paymentRemainder(billTotalPaise, [
          first,
          second.remainder,
        ]);
        if (cancelled) {
          return;
        }
        setRemainder(total.remainder);
        const cashIndex = payments.findIndex((row) => row.method === "cash");
        const cash = cashIndex < 0 ? null : payments[cashIndex];
        const tender = cash ? rupeesToPaise(cash.tender) : null;
        const cashDue = cashIndex === 0 ? first : second.remainder;
        if (cash && tender !== null && cashDue > 0) {
          const result = await tenderResult(cashDue, tender);
          if (!cancelled) {
            setChangePaise(result.changePaise);
            setShortPaise(result.shortPaise);
          }
        } else {
          setChangePaise(null);
          setShortPaise(null);
        }
        return;
      }

      setSplitAmount(null);
      const amounts = payments.length === 1 ? [duePaise] : [];
      const total = await paymentRemainder(billTotalPaise, amounts);
      if (cancelled) {
        return;
      }
      setRemainder(total.remainder);
      const cash = payments[0]?.method === "cash" ? payments[0] : null;
      const tender = cash ? rupeesToPaise(cash.tender) : null;
      if (cash && tender !== null && duePaise > 0) {
        const result = await tenderResult(duePaise, tender);
        if (!cancelled) {
          setChangePaise(result.changePaise);
          setShortPaise(result.shortPaise);
        }
      } else {
        setChangePaise(null);
        setShortPaise(null);
      }
    }

    void updateRemainder();
    return () => {
      cancelled = true;
    };
  }, [checkoutOpen, payments, quote, settlingBill]);

  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      const now = latest.current;
      const target = event.target instanceof HTMLElement ? event.target : null;
      const searchInput =
        searchRef.current ??
        document.querySelector<HTMLInputElement>('input[type="search"]');
      const action = registerShortcut(
        {
          key: event.key,
          altKey: event.altKey,
          ctrlKey: event.ctrlKey,
          metaKey: event.metaKey,
          repeat: event.repeat,
          defaultPrevented: event.defaultPrevented,
          typing: target?.tagName === "INPUT" || target?.tagName === "TEXTAREA",
          inButton: Boolean(target?.closest("button, a")),
          inCheckoutBack: Boolean(target?.closest("[data-checkout-back]")),
          inSearch: target !== null && target === searchInput,
        },
        {
          requestOpen: Boolean(now.askRule),
          draftOpen: Boolean(now.draft),
          discountOpen: now.discountOpen,
          overlayOpen: Boolean(
            now.draft ||
            now.discountOpen ||
            now.guestOpen ||
            now.floorOpen ||
            now.unpaidOpen ||
            now.checkoutStep ||
            now.openBill ||
            now.receiptOpen,
          ),
          checkoutStep: now.checkoutStep,
          isOffline: now.isOffline,
          canPay: now.canPay,
          savedBillOpen: now.savedBillOpen,
          linesCount: now.linesCount,
          paymentsCount: now.paymentsCount,
          heldOpen: false,
          doneOpen: now.receiptOpen,
          hasSearchText: now.hasSearchText,
        },
      );
      if (action === "none") {
        return;
      }
      event.preventDefault();
      switch (action) {
        case "closeRequest":
          setAskRule(null);
          setAskReason("");
          return;
        case "closeOverlays":
          setDraft(null);
          setDiscountOpen(false);
          setGuestOpen(false);
          setFloorOpen(false);
          setUnpaidOpen(false);
          setCheckoutStep(null);
          setSettlingBill(null);
          setPrintProblem(null);
          setOpenBill(null);
          setReceiptOpen(false);
          return;
        case "focusSearch":
          searchRef.current?.focus();
          return;
        case "newTab":
          now.newTab();
          return;
        case "discounts":
          setMoreDiscounts(false);
          setDiscountOpen(true);
          return;
        case "payOffline":
          setMessage(
            "No internet. Bills cannot be saved until you are back online.",
          );
          return;
        case "startCash":
          now.startCash();
          return;
        case "openCheckout":
          now.openCheckout();
          return;
        case "settleOpenBill":
          now.settleOpenBill();
          return;
        case "needItem":
          setMessage("Add an item before paying.");
          return;
        case "sendRequest":
          now.sendRequest();
          return;
        case "confirmDraft":
          now.confirm();
          return;
        case "proceed":
          now.proceed();
          return;
        case "pay":
          now.pay();
          return;
        case "addFirstMatch": {
          const first = now.visible.find(
            (item) => item.available && item.variants.length > 0,
          );
          if (first) {
            // Add it, then clear the search for the next item. Items with
            // add-ons open their dialog, which returns focus here after.
            now.chooseItem(first);
            now.clearSearch();
          }
          return;
        }
        case "clearSearch":
          now.clearSearch();
          return;
        case "enterGrid":
          document
            .querySelector<HTMLElement>(
              "[data-catalog-index]:not([aria-disabled='true']):not(:disabled)",
            )
            ?.focus();
          return;
        case "newOrder":
          now.newOrder();
          return;
        case "reprint":
          now.reprint();
          return;
        case "closeTab":
          now.closeTab();
          return;
        case "swallow":
          return;
        default:
          if (action.startsWith("switchTab:")) {
            now.switchTabNumber(Number(action.slice("switchTab:".length)));
          }
          return;
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  latest.current.confirm = confirmDraft;
  latest.current.sendRequest = sendDiscountRequest;
  latest.current.pay = () => {
    void takePayment();
  };
  latest.current.newTab = newOrderTab;
  latest.current.closeTab = () => requestCloseTab(tabsView.activeId);
  latest.current.switchTabNumber = (position: number) => {
    const tab = tabsView.tabs[position - 1];
    if (tab) {
      switchOrderTab(tab.id);
    }
  };
  latest.current.chooseItem = chooseItem;
  latest.current.clearSearch = clearSearchBox;
  latest.current.hasSearchText = search.trim().length > 0;
  latest.current.newOrder = startNewOrder;
  latest.current.reprint = () => {
    void reprintBill();
  };
  latest.current.openCheckout = openCheckout;
  latest.current.proceed = proceedToPayment;
  latest.current.startCash = () => {
    if (payments.length === 0) {
      chooseMethod("cash");
    }
  };

  function openItem(item: RegisterItem) {
    if (!item.available || item.variants.length === 0) {
      setMessage(
        item.available
          ? "This item has no price."
          : "That item is unavailable.",
      );
      return;
    }
    setDraft({
      item,
      variantId: item.variants[0]?.id ?? "",
      addonIds: [],
      note: "",
    });
    setMessage(null);
  }

  /** Empty the product search and put the cursor back in it. */
  function clearSearchBox() {
    setSearch("");
    searchRef.current?.focus();
  }

  function chooseItem(item: RegisterItem) {
    if (!item.available || item.variants.length === 0) {
      setMessage(
        item.available
          ? "This item has no price."
          : "That item is unavailable.",
      );
      return;
    }
    const needsChoice = item.variants.length > 1 || item.groups.length > 0;
    if (needsChoice) {
      openItem(item);
      return;
    }
    const variant = item.variants[0];
    if (!variant) {
      return;
    }
    setSavedBill(null);
    setLines((currentLines) =>
      addOrIncrement(currentLines, {
        key: crypto.randomUUID(),
        variantId: variant.id,
        addonIds: [],
        qty: 1,
        note: "",
        label: itemLabel(item.name, variant.name),
        itemName: item.name,
        variantName: variant.name,
        imageUrl: item.imageUrl,
      }),
    );
    setFlash({ itemId: item.id, nonce: Date.now() });
    setMessage(null);
  }

  function confirmDraft() {
    const current = latest.current.draft;
    if (!current || !current.variantId) {
      return;
    }
    for (const group of current.item.groups) {
      const chosen = group.addons.filter((addon) =>
        current.addonIds.includes(addon.id),
      ).length;
      if (chosen < group.min || chosen > group.max) {
        setMessage(
          `${group.name} needs between ${group.min} and ${group.max}.`,
        );
        return;
      }
    }
    const variant = current.item.variants.find(
      (item) => item.id === current.variantId,
    );
    setSavedBill(null);
    setLines((currentLines) =>
      addOrIncrement(currentLines, {
        key: crypto.randomUUID(),
        variantId: current.variantId,
        addonIds: current.addonIds,
        qty: 1,
        note: current.note,
        label: itemLabel(current.item.name, variant?.name),
        itemName: current.item.name,
        variantName: variant?.name ?? "",
        imageUrl: current.item.imageUrl,
      }),
    );
    setFlash({ itemId: current.item.id, nonce: Date.now() });
    setDraft(null);
    setSearch("");
    searchRef.current?.focus();
  }

  /** Null when this person may apply the discount at once. */
  function askState(rule: RegisterDiscount): keyof typeof requestNote | null {
    if (!mustAsk || !rule.requiresManager) {
      return null;
    }
    return requestState(discountRequests, rule.id, lines, Date.now()) ?? "ask";
  }

  function closeDiscountRequest() {
    setAskRule(null);
    setAskReason("");
    setMessage(null);
  }

  function toggleDiscount(rule: RegisterDiscount) {
    if (discountIds.includes(rule.id)) {
      setDiscountIds((current) => current.filter((id) => id !== rule.id));
      return;
    }
    if (askState(rule) !== null && askState(rule) !== "approved") {
      setAskRule(rule);
      setAskReason("");
      setMessage(null);
      requestAnimationFrame(() => askInputRef.current?.focus());
      return;
    }
    setDiscountIds((current) => [...current, rule.id]);
    setDiscountOpen(false);
  }

  function sendDiscountRequest() {
    const rule = latest.current.askRule;
    const orderRef = orderRefOf(lines);
    if (!rule || !orderRef || !quote || busy) {
      return;
    }
    if (!isWrittenReason(askReason)) {
      setMessage("Say why, in at least 3 letters.");
      return;
    }
    setBusy(true);
    void requestDiscount({
      ruleId: rule.id,
      orderRef,
      subtotalPaise: quote.subtotal_paise,
      reason: askReason,
    })
      .catch(() => ({ error: "No internet. The request was not sent." }))
      .then(async (result) => {
        setBusy(false);
        if (result.error) {
          setMessage(result.error);
          return;
        }
        setAskRule(null);
        setAskReason("");
        setMessage(null);
        await reloadDiscountRequests();
      });
  }

  function openDiscountPicker() {
    setMoreDiscounts(false);
    setDiscountOpen(true);
  }

  function closeDiscountPicker() {
    setDiscountOpen(false);
    setAskRule(null);
    setAskReason("");
  }

  function openCheckout() {
    if (!hasOpenShift) {
      setShiftAlertOpen(true);
      return;
    }
    if (editing) {
      setMessage("Save the changes or cancel the edit first.");
      return;
    }
    if (orderType !== "dine_in" && orderType !== "takeaway") {
      setOrderType(defaultOrderType(enabledOrderTypes));
    }
    setPayments([emptyPayRow("cash")]);
    setActiveAmount({ index: 0, field: "tender" });
    setMessage(null);
    setKindChosen(false);
    setCheckoutStep("pay");
    requestAnimationFrame(() => cashReceivedRef.current?.focus());
  }

  /** "" clears the choice: the cashier must pick again before Complete. */
  function selectKind(kind: CheckoutKind | "") {
    if (kind === "") {
      setKindChosen(false);
      setTableChosen(false);
      setMessage(null);
      return;
    }
    // A table belongs to one room: another type starts without one.
    setTableId(kind === "ac" ? firstAcTableId : null);
    setTableChosen(false);
    setNonAc(kind === "non_ac");
    setOrderType(kind === "takeaway" ? "takeaway" : "dine_in");
    setKindChosen(true);
    setMessage(null);
    // AC asks for a table next; otherwise go straight to the cash amount.
    if (kind !== "ac") {
      requestAnimationFrame(() => cashReceivedRef.current?.focus());
    }
  }

  /** One method for the whole bill. */
  function chooseMethod(method: TenderMethod) {
    cashTenderTouched.current = false;
    setPayments([
      emptyPayRow(method, method === "upi" ? defaultUpiChannelId : null),
    ]);
    setMessage(null);
    setActiveAmount({ index: 0, field: "tender" });
    requestAnimationFrame(() => {
      if (method === "cash") {
        cashReceivedRef.current?.focus();
      } else {
        // UPI and card take the whole total: focus the popup itself.
        document.querySelector<HTMLElement>(".pos-checkout")?.focus();
      }
    });
  }

  /** Split payment: exactly two rows, the second paid by the remainder. */
  function setSplit(on: boolean) {
    setMessage(null);
    setPayments((current) => {
      const first = current[0] ?? emptyPayRow("cash");
      if (!on) {
        return [{ ...first, amount: "" }];
      }
      const other: TenderMethod = first.method === "cash" ? "upi" : "cash";
      return [
        first,
        emptyPayRow(other, other === "upi" ? defaultUpiChannelId : null),
      ];
    });
    setActiveAmount({ index: 0, field: on ? "amount" : "tender" });
    requestAnimationFrame(() =>
      (on ? cashAmountRef : cashReceivedRef).current?.focus(),
    );
  }

  function setRowMethod(index: number, method: TenderMethod) {
    setPayments((current) =>
      current.map((row, rowIndex) =>
        rowIndex === index
          ? {
              ...emptyPayRow(
                method,
                method === "upi" ? defaultUpiChannelId : null,
              ),
              amount: row.amount,
            }
          : row,
      ),
    );
  }

  function updateRow(index: number, patch: Partial<PayRow>) {
    if (patch.tender !== undefined) {
      cashTenderTouched.current = true;
    }
    setPayments((current) =>
      current.map((row, rowIndex) =>
        rowIndex === index ? { ...row, ...patch } : row,
      ),
    );
  }

  /** On-screen keypad for the focused cash or split amount. */
  /** Types one key into an amount, from the keypad or the keyboard. */
  function keypad(index: number, field: "tender" | "amount", key: string) {
    const row = payments[index];
    if (!row) {
      return;
    }
    setNumLockOff(false);
    updateRow(index, { [field]: applyAmountKey(row[field], key) });
  }

  /** The amount the keypad and the keyboard type into right now. */
  function activeTarget(): {
    index: number;
    field: "tender" | "amount";
  } | null {
    const row = payments[activeAmount.index];
    if (!row) {
      return null;
    }
    if (activeAmount.field === "tender" && row.method !== "cash") {
      return payments.length === 2 && activeAmount.index === 0
        ? { index: 0, field: "amount" }
        : null;
    }
    return activeAmount;
  }

  /** Digits, point, Backspace and Delete from the keyboard or numpad. */
  function onCheckoutKeyDown(event: ReactKeyboardEvent<HTMLElement>) {
    if (isNumpadWithNumLockOff({ code: event.code, key: event.key })) {
      setNumLockOff(true);
    }
    const element = event.target as HTMLElement;
    if (element.tagName === "INPUT" || element.tagName === "TEXTAREA") {
      return; // the field types for itself
    }
    const key = amountKeyFromEvent(event);
    const target = activeTarget();
    if (!key || !target) {
      return;
    }
    event.preventDefault();
    keypad(target.index, target.field, key);
  }

  function chooseTable(id: string | null) {
    setTableId(id);
    setTableChosen(id !== null);
  }

  function startNewOrder() {
    setTableChosen(false);
    setReceiptOpen(false);
    setReceipts([]);
    setPaidTotalPaise(null);
    setPrintProblem(null);
    setTillCash(null);
    setIsReprinting(false);
    setReprintError(null);
    setMessage(null);
    requestAnimationFrame(() => searchRef.current?.focus());
  }

  /** Sends one bill to the printer. Before payment it shows the amount due. */
  function sendBill(
    bill: Receipt,
    options: { isProvisional?: boolean; cashTender?: CashTender | null } = {},
  ) {
    return requestPrint({
      kind: "bill",
      paper: PRINT_PAPER,
      billId: bill.billId,
      text: formatReceiptSlip(bill, {
        ...options,
        cols: bill.receiptCols ?? 48,
      }),
    });
  }

  /** Re-send only the customer bills (not KOTs) from Order complete. */
  async function reprintBill() {
    if (receipts.length === 0 || isReprinting) {
      return;
    }
    setIsReprinting(true);
    setReprintError(null);
    let problem: string | null = null;
    for (const bill of receipts) {
      const printed = await sendBill(bill, {
        cashTender: receipts.length === 1 ? tillCash : null,
      });
      problem ??= printed.error;
      // Every print is in the audit log, reprints too.
      const logged = await recordBillPrint({
        billId: bill.billId,
        totalPaise: bill.totalPaise,
        printed: printed.error === null,
      }).catch(() => ({ error: "No internet. The reprint was not logged." }));
      problem ??= logged.error;
    }
    setIsReprinting(false);
    setReprintError(problem);
    if (!problem) {
      setPrintProblem(null);
    }
  }

  function closeCheckout() {
    setCheckoutStep(null);
    setSettlingBill(null);
    setPrintProblem(null);
    clearChangeReason();
    if (!receiptOpen) {
      setReceipts([]);
    }
  }

  function proceedToPayment() {
    if (!latest.current.canProceed) {
      return;
    }
    setMessage(null);
    setCheckoutStep("pay");
  }

  /** The catalog's scroll box; each tab remembers its position. */
  function catalogScroller() {
    return document.querySelector<HTMLElement>(".pos-grid-scroll");
  }

  /** The working tabs with the active tab's scroll position written in. */
  function tabsWithPlace() {
    return updateActive(tabsView, {
      view: {
        categoryId,
        search,
        scrollTop: catalogScroller()?.scrollTop ?? 0,
      },
    });
  }

  function restoreView(view: TabView) {
    setCategoryId(
      view.categoryId && categories.some((item) => item.id === view.categoryId)
        ? view.categoryId
        : (categories[0]?.id ?? ""),
    );
    setSearch(view.search);
    requestAnimationFrame(() =>
      requestAnimationFrame(() => {
        const scroller = catalogScroller();
        if (scroller) {
          scroller.scrollTop = view.scrollTop;
        }
      }),
    );
  }

  /** Loads a tab's workspace: cart, customer and catalog place. */
  function loadTab(tab: TabsState<CartLine, CustomerCard>["tabs"][number]) {
    restoreView(tab.view);
    setLines(tab.lines);
    setDiscountIds(tab.discountIds);
    setOrderNote(tab.orderNote);
    setCustomer(tab.customer);
    setCustomerName("");
    setCustomerPhone("");
    setQuote(null);
    setSavedBill(tab.savedBill);
    setMessage(null);
  }

  function switchOrderTab(id: string) {
    if (id === tabsView.activeId) {
      return;
    }
    if (editing) {
      setMessage("Save the changes or cancel the edit first.");
      return;
    }
    const next = switchTab(tabsWithPlace(), id);
    setTabs(next);
    loadTab(activeTab(next));
  }

  function newOrderTab() {
    if (editing) {
      setMessage("Save the changes or cancel the edit first.");
      return;
    }
    if (tabsView.tabs.length >= MAX_TABS) {
      setMessage(`Up to ${MAX_TABS} open orders. Finish or close one first.`);
      return;
    }
    const next = createTab(tabsWithPlace(), crypto.randomUUID());
    setTabs(next);
    loadTab(activeTab(next));
    requestAnimationFrame(() => searchRef.current?.focus());
  }

  /** An empty tab closes at once; one with items asks first. */
  function requestCloseTab(id: string) {
    if (editing) {
      setMessage("Save the changes or cancel the edit first.");
      return;
    }
    const tab = tabsView.tabs.find((item) => item.id === id);
    if (!tab) {
      return;
    }
    if (tabItemCount(tab) > 0) {
      setClosingTabId(id);
      return;
    }
    closeOrderTab(id);
  }

  function closeOrderTab(id: string) {
    const wasActive = id === tabsView.activeId;
    const next = closeTab(tabsWithPlace(), id, crypto.randomUUID());
    setTabs(next);
    if (wasActive) {
      loadTab(activeTab(next));
    }
    setClosingTabId(null);
  }

  /** Right-click "Close others": asks first when any of them has items. */
  function requestCloseOthers(id: string) {
    if (editing) {
      setMessage("Save the changes or cancel the edit first.");
      return;
    }
    if (otherTabsWithItems(tabsView, id).length > 0) {
      setClosingOthersOf(id);
      return;
    }
    closeOthers(id);
  }

  function closeOthers(id: string) {
    const wasActive = id === tabsView.activeId;
    const next = closeOtherTabs(tabsWithPlace(), id);
    setTabs(next);
    if (!wasActive) {
      loadTab(activeTab(next));
    }
    setClosingOthersOf(null);
  }

  function paymentDuePaise() {
    return settlingBill?.totalPaise ?? quote?.total_paise ?? null;
  }

  function paymentFirstPaise() {
    const row = payments[0];
    if (!row) {
      return null;
    }
    const amount = rupeesToPaise(row.amount);
    return amount !== null && amount > 0 ? amount : null;
  }

  /** Chosen customer, or a new one saved now from name and phone. */
  async function customerForBill(): Promise<
    { ok: true; id: string | null } | { ok: false }
  > {
    const fields = customerFieldState({
      name: customerName,
      phone: customerPhone,
      selected: customer,
      matches: 0,
    });
    if (!fields.canComplete) {
      setMessage(fields.message);
      return { ok: false };
    }
    if (customer || fields.kind !== "new") {
      return { ok: true, id: customer?.id ?? null };
    }
    const saved = await findCustomer(
      customerPhone,
      customerName.trim() || "Guest",
    );
    if (saved.error || !saved.customer) {
      setMessage(saved.error ?? "The customer was not saved.");
      return { ok: false };
    }
    setCustomer(saved.customer);
    return { ok: true, id: saved.customer.id };
  }

  /** Links the customer to open bills that do not have them yet. */
  async function linkCustomer(
    bill: SettlingBill,
    customerId: string | null,
  ): Promise<boolean> {
    if (!customerId || customerId === bill.customerId) {
      return true;
    }
    for (const part of bill.bills) {
      const attached = await attachOpenBillCustomer({
        billId: part.id,
        customerId,
      });
      if (attached.error) {
        setMessage(attached.error);
        return false;
      }
    }
    return true;
  }

  /**
   * Kitchen slips of a browser till, as soon as the order is saved. The
   * desktop till has its own queue.
   */
  async function printKitchenSlips(bill: {
    billId: string;
    orderType: string;
    receiptCols?: number | null;
  }) {
    if (TILL_PRINTS_KOTS || !printCounterKot || !printsKot(bill)) {
      return;
    }
    // Arrival already printed QR tickets: only missed ones print here.
    const kitchen = await listKots(bill.billId);
    for (const slip of slipsForSettlementPrint(kitchen.slips)) {
      // A separate job for each slip, never added to the bill.
      const printed = await requestPrint({
        kind: "kot",
        paper: PRINT_PAPER,
        billId: bill.billId,
        text: formatKotSlip(slip, bill.receiptCols ?? 48),
      });
      if (printed.error) {
        setMessage(printed.error);
        return;
      }
      const marked = await markKotPrinted(slip.kotId);
      if (marked.error) {
        setMessage(marked.error);
      }
    }
  }

  /**
   * The order is saved: from here the bill is what is paid, not the cart.
   * Going back keeps it in this tab, and in Unpaid bills.
   */
  function keepPlacedBill(bill: SettlingBill) {
    const first = bill.bills[0];
    if (!first) {
      return;
    }
    const isOnlyBill = bill.bills.length === 1;
    setSavedBill({
      id: first.id,
      billNo: first.billNo,
      totalPaise: first.totalPaise,
      lines: isOnlyBill
        ? lines.map((line, index) => ({
            key: line.key,
            itemName: quotedItems[index]?.item_name || line.itemName,
            variantName: quotedItems[index]?.variant_name || line.variantName,
            qty: line.qty,
            note: line.note,
            preTaxPaise: quotedItems[index]?.pre_tax_paise ?? 0,
            imageUrl: line.imageUrl,
          }))
        : [],
    });
    if (!isOnlyBill) {
      void loadSavedBill(first).then((loaded) => {
        if (loaded) {
          setSavedBill((current) =>
            current?.id === loaded.id ? loaded : current,
          );
        }
      });
    }
    setLines([]);
    setQuote(null);
    setDiscountIds([]);
    setOrderNote("");
    setDraftNo((current) => current + 1);
  }

  /** Step 1: save the order, then print the bill with the amount due. */
  async function printForPayment() {
    if (!settlingBill && lines.length === 0) {
      setMessage("Add an item before paying.");
      return;
    }
    if (!settlingBill && !kindChosen) {
      setMessage("Choose AC, Non-AC or Takeaway.");
      return;
    }
    if (!settlingBill && checkoutKind === "ac" && (!tableId || !tableChosen)) {
      setMessage("Choose a table in the AC room.");
      return;
    }
    const buyer = await customerForBill();
    if (!buyer.ok) {
      return;
    }
    let bill = settlingBill;
    if (bill) {
      if (!(await linkCustomer(bill, buyer.id))) {
        return;
      }
    } else {
      const placed = await placeRegister({ ...payload, customerId: buyer.id });
      if (placed.error || !placed.bill || typeof placed.bill !== "object") {
        setMessage(placed.error ?? "The order was not saved.");
        return;
      }
      const placedType = payload.orderType;
      const placedIds = (
        (placed.bill as { id: string; bills?: { id: string }[] }).bills ?? [
          placed.bill as { id: string },
        ]
      ).map((part) => part.id);
      // The kitchen starts now; neither paper nor payment waits for it.
      if (TILL_PRINTS_KOTS) {
        void runKotQueue();
      } else {
        void (async () => {
          for (const billId of placedIds) {
            await printKitchenSlips({ billId, orderType: placedType });
          }
        })().catch(() => {
          setMessage("The KOT did not print. Reprint it from Requests.");
        });
      }
      // Bill-by-counter returns one bill per kitchen counter.
      const saved = placed.bill as {
        id: string;
        bill_no: string;
        total_paise: number;
        bills?: { id: string; bill_no: string; total_paise: number }[];
      };
      const parts = (saved.bills?.length ? saved.bills : [saved]).map(
        (part) => ({
          id: part.id,
          billNo: part.bill_no,
          totalPaise: part.total_paise,
        }),
      );
      bill = {
        id: saved.id,
        billNo: parts.map((part) => part.billNo).join(", "),
        totalPaise: quote?.total_paise ?? saved.total_paise,
        bills: parts,
        print: "needed",
        needsReason: false,
        customerId: buyer.id,
      };
      // Before printing, so a lost connection never bills the cart twice.
      setSettlingBill(bill);
      keepPlacedBill(bill);
    }
    const result = await printOpenBills(
      bill.bills.map((part) => part.id),
      {
        load: loadReceipt,
        print: (open) => sendBill(open, { isProvisional: true }),
        record: recordBillPrint,
        readState: loadPrintState,
      },
    );
    setReceipts(result.receipts);
    setPrintProblem(result.printError);
    if (result.error || !result.state) {
      setMessage(result.error ?? "The bill could not be printed.");
      return;
    }
    setSettlingBill(settlingFrom(result.state, buyer.id ?? bill.customerId));
    setMessage(null);
    requestAnimationFrame(() => cashReceivedRef.current?.focus());
    // A bill saved earlier: only KOTs that did not print yet.
    if (settlingBill) {
      for (const open of result.receipts) {
        await printKitchenSlips(open);
      }
    }
  }

  /** Enter in checkout: print the bill first, then take the payment. */
  async function takePayment() {
    if (working.current) {
      return;
    }
    if (isOffline || (typeof navigator !== "undefined" && !navigator.onLine)) {
      setMessage(
        "No internet. Payments cannot be saved until you are back online.",
      );
      return;
    }
    if (!hasOpenShift) {
      setMessage("Open a shift before settling.");
      return;
    }
    if (settlingBill?.print === "checking") {
      return;
    }
    working.current = true;
    setBusy(true);
    try {
      if (needsPrint) {
        await printForPayment();
      } else {
        await settlePrintedBill();
      }
    } catch {
      setMessage(
        settlingBill
          ? "No internet. The bill is saved and not paid yet. Try again when you are back online."
          : "No internet. Bills cannot be saved. Your current order is kept on this computer.",
      );
    } finally {
      working.current = false;
      setBusy(false);
    }
  }

  /**
   * Edit items: the printed bill's lines go back into the cart. The bill
   * itself is not touched until the change is saved.
   */
  async function startEdit() {
    const bill = settlingBill;
    if (!bill || bill.bills.length !== 1 || busy) {
      return;
    }
    setBusy(true);
    const loaded = await loadBillForEdit(bill.id).catch(() => ({
      edit: null,
      error: "No internet. Try again.",
    }));
    setBusy(false);
    if (!loaded.edit) {
      setMessage(loaded.error);
      return;
    }
    const edit = loaded.edit;
    closeCheckout();
    setEditing({
      billId: edit.billId,
      billNo: edit.billNo,
      revisionNo: edit.revisionNo,
      totalPaise: edit.totalPaise,
      orderType: edit.orderType,
      floorId: edit.floorId,
      previousSaved: savedBill,
      reasonCode: null,
      reasonOther: "",
    });
    setSavedBill(null);
    setLines(edit.lines);
    setDiscountIds(edit.discountIds);
    setOrderNote(edit.orderNote);
    setQuote(null);
    setMessage(null);
  }

  /** Cancel: back to Settle, with the printed bill as it was. */
  function cancelEdit() {
    const edit = editing;
    if (!edit) {
      return;
    }
    setEditing(null);
    setLines([]);
    setDiscountIds([]);
    setOrderNote("");
    setQuote(null);
    setMessage(null);
    setSavedBill(edit.previousSaved);
    beginSettlement({
      id: edit.billId,
      billNo: edit.billNo,
      totalPaise: edit.totalPaise,
    });
  }

  /**
   * Save and print: Postgres revises the bill under the same number, or keeps
   * a cashier's change for a manager to approve.
   */
  async function saveEdit() {
    const edit = editing;
    if (!edit || busy) {
      return;
    }
    const reason = editReasonText(edit.reasonCode, edit.reasonOther);
    if (!reason || !edit.reasonCode) {
      setMessage("Choose why the bill is changed.");
      return;
    }
    if (lines.length === 0) {
      setMessage("Add at least one item.");
      return;
    }
    const input = {
      billId: edit.billId,
      expectedRevision: edit.revisionNo,
      lines: lines.map((line) => ({
        variantId: line.variantId,
        addonIds: line.addonIds,
        qty: line.qty,
        note: line.note,
      })),
      discountIds,
      orderNote,
      reasonCode: edit.reasonCode,
      reason,
    };
    setBusy(true);
    const saved = await reviseOpenBill(input).catch(() => ({
      result: null,
      error: "No internet. The bill was not changed.",
    }));
    setBusy(false);
    if (!saved.result) {
      // Changed on another device: Cancel reloads the bill.
      setMessage(saved.error);
      return;
    }
    const answer = saved.result;
    if (answer.status === "pending") {
      setEditing(null);
      setLines([]);
      setDiscountIds([]);
      setOrderNote("");
      setQuote(null);
      setSavedBill(edit.previousSaved);
      setInfoNotice(
        `Rev ${answer.revisionNo + 1} of ${edit.billNo} waits for a manager. The bill stays as it was until then.`,
      );
      return;
    }
    setEditing(null);
    // The tab shows the revised bill; the cart is emptied.
    keepPlacedBill({
      id: answer.billId,
      billNo: answer.billNo,
      totalPaise: answer.totalPaise,
      bills: [
        {
          id: answer.billId,
          billNo: answer.billNo,
          totalPaise: answer.totalPaise,
          revisionNo: answer.revisionNo,
        },
      ],
      print: "needed",
      needsReason: false,
      customerId: null,
    });
    setInfoNotice(
      `${answer.billNo} is now Rev ${answer.revisionNo}. Same bill number and token.`,
    );
    // The kitchen gets what changed, as soon as it is saved.
    if (TILL_PRINTS_KOTS) {
      void runKotQueue();
    } else {
      void printKitchenSlips({
        billId: answer.billId,
        orderType: edit.orderType,
      }).catch(() => {
        setMessage("The KOT did not print. Reprint it from Requests.");
      });
    }
    printAfterEdit.current = answer.billId;
    beginSettlement({
      id: answer.billId,
      billNo: answer.billNo,
      totalPaise: answer.totalPaise,
    });
  }

  // The new bill goes to the bill printer as soon as Settle has it.
  useEffect(() => {
    if (
      settlingBill &&
      printAfterEdit.current === settlingBill.id &&
      settlingBill.print === "needed" &&
      !busy
    ) {
      printAfterEdit.current = null;
      void printForPayment();
    }
    // printForPayment reads the settling bill it is called with.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [settlingBill, busy]);

  /** Print again before payment, for torn paper or a printer put right. */
  async function printAgain() {
    if (working.current || !settlingBill) {
      return;
    }
    working.current = true;
    setBusy(true);
    try {
      await printForPayment();
    } catch {
      setMessage("No internet. The bill was not printed.");
    } finally {
      working.current = false;
      setBusy(false);
    }
  }

  /** Shows the paid bills. Nothing prints here: the guest has the bill. */
  async function finishOrder(
    billIds: string[],
    totalPaise: number | null,
    tender: CashTender | null,
  ) {
    const paid: Receipt[] = [];
    let problem: string | null = null;
    for (const id of billIds) {
      const loaded = await loadReceipt(id);
      if (loaded.receipt) {
        paid.push(loaded.receipt);
      } else {
        problem ??= loaded.error ?? "The paid bill could not be loaded.";
      }
    }
    setReceipts(paid);
    setPaidTotalPaise(totalPaise ?? paid[0]?.totalPaise ?? null);
    setTillCash(tender);
    setReceiptOpen(paid.length > 0);
    setLines([]);
    setQuote(null);
    setSavedBill(null);
    setSettlingBill(null);
    setDiscountIds([]);
    setOrderNote("");
    setCustomer(null);
    setCustomerName("");
    setCustomerPhone("");
    setNonAc(false);
    setCheckoutStep(null);
    setOpenBill(null);
    setPayments([]);
    clearChangeReason();
    setMessage(problem);
  }

  const changeReason = printChangeReasonText(changeChoice, changeOther);

  /** Step 2: the guest has the bill. Take the payment and settle. */
  async function settlePrintedBill() {
    if (!settlingBill) {
      return;
    }
    const bill = settlingBill;
    const duePaise = bill.totalPaise;
    if (bill.needsReason && !changeReason) {
      setMessage("This bill changed after it was printed. Say why.");
      return;
    }
    const plan = planTenders({
      split: payments.length === 2,
      rows: payments.flatMap((row) =>
        row.method === "cash" || row.method === "upi" || row.method === "card"
          ? [{ method: row.method, amount: row.amount, received: row.tender }]
          : [],
      ),
      duePaise,
      remainderPaise: splitAmount,
    });
    if (!plan.ok) {
      setMessage(tenderProblemMessage[plan.reason]);
      return;
    }
    if (bill.bills.length > 1 && plan.payments.length > 1) {
      setMessage(
        "This order has one bill per counter. Use one payment method, or go back and pay each bill from Unpaid bills.",
      );
      return;
    }
    const amounts = plan.payments.map((planned, index) => {
      const row = payments[index];
      return {
        method: planned.method,
        amountPaise: planned.amountPaise,
        reference: row?.reference || undefined,
        channelId: row?.channelId ?? undefined,
        utrLast4: row?.utrLast4 || undefined,
        noUtrReason:
          planned.method === "upi" && row && !row.utrLast4
            ? (noUtrReasonText(row.noUtrChoice, row.noUtrOther) ?? undefined)
            : undefined,
      };
    });
    const upiPayment = amounts.find((row) => row.method === "upi");
    if (upiPayment) {
      if (!upiPayment.channelId) {
        setMessage("Choose a UPI account or QR.");
        return;
      }
      if (upiPayment.utrLast4 && !/^[0-9]{4}$/.test(upiPayment.utrLast4)) {
        setMessage("Enter the last 4 digits of the UTR.");
        return;
      }
      if (!upiPayment.utrLast4 && !upiPayment.noUtrReason) {
        setMessage("Say why there is no UTR.");
        return;
      }
    }
    const cashPayment = amounts.find((row) => row.method === "cash");
    // Cash handed over and the change, for the printed bill. The change is
    // asked of the server here, so a quick Enter never prints a stale figure.
    let tenderForBill: CashTender | null = null;
    const plannedCash = plan.payments.find((row) => row.method === "cash");
    if (cashPayment && plannedCash?.receivedPaise !== undefined) {
      const tendered = plannedCash.receivedPaise;
      try {
        const change = await tenderResult(cashPayment.amountPaise, tendered);
        if (change.changePaise !== null && !change.error) {
          tenderForBill = {
            receivedPaise: tendered,
            changePaise: change.changePaise,
          };
        }
      } catch {
        // The bill prints without the received and change lines.
      }
    }
    const staticChannel = amounts.find((row) => {
      const channel = channels.find((item) => item.id === row.channelId);
      return channel?.type === "phonepe_static";
    });
    if (staticChannel) {
      try {
        await phonepeStaticAdapter.verify({
          amountPaise: staticChannel.amountPaise,
        });
      } catch (error) {
        setMessage(error instanceof Error ? error.message : "NOT_CONFIGURED");
        return;
      }
    }
    const balance = await paymentRemainder(
      duePaise,
      amounts.map((row) => row.amountPaise),
    );
    setRemainder(balance.remainder);
    if (balance.remainder !== 0) {
      setMessage("Payments must equal the bill total.");
      return;
    }
    const buyer = await customerForBill();
    if (!buyer.ok || !(await linkCustomer(bill, buyer.id))) {
      return;
    }
    const waiting: PendingBill[] = [];
    const method = amounts[0];
    for (const part of bill.bills) {
      // Each counter bill is settled for its own server total.
      const settled = await settleBill({
        billId: part.id,
        payments:
          bill.bills.length > 1 && method
            ? [{ ...method, amountPaise: part.totalPaise }]
            : amounts,
        changeReason: bill.needsReason
          ? (changeReason ?? undefined)
          : undefined,
        expectedRevision: part.revisionNo,
      });
      if (settled.error) {
        setMessage(settled.error);
        await refreshSettling(bill);
        return;
      }
      const outcome =
        settled.bill && typeof settled.bill === "object"
          ? (settled.bill as {
              status?: string;
              bill_no?: string;
              payments?: OpenPayment[];
            })
          : null;
      if (outcome?.status === "open") {
        waiting.push({
          id: part.id,
          billNo: outcome.bill_no ?? part.billNo,
          payments: outcome.payments ?? [],
        });
      }
    }
    const billIds = bill.bills.map((part) => part.id);
    if (waiting.length > 0) {
      setOpenBill({ waiting, billIds });
      setPaidTotalPaise(bill.totalPaise);
      setSettlingBill(null);
      setSavedBill(null);
      setMessage(
        "UPI is waiting for the merchant app or soundbox. The bill stays open until you confirm it.",
      );
      return;
    }
    await finishOrder(billIds, bill.totalPaise, tenderForBill);
  }

  /**
   * After a refused settle: the bill may have changed on another device, so
   * show the total, the paper and the reason the server asks for now.
   */
  async function refreshSettling(bill: SettlingBill) {
    const read = await loadPrintState(bill.bills.map((part) => part.id));
    if (!read.state) {
      return;
    }
    const unpaid = read.state.bills.filter((part) => part.status === "open");
    if (unpaid.length === 0) {
      // The payment went through before the connection dropped.
      if (read.state.bills.every((part) => part.status === "settled")) {
        await finishOrder(
          bill.bills.map((part) => part.id),
          read.state.totalPaise,
          null,
        );
      }
      return;
    }
    if (unpaid.length < read.state.bills.length) {
      // Some counter bills are paid already: only the rest is still due.
      const rest = await loadPrintState(unpaid.map((part) => part.id));
      if (rest.state) {
        setSettlingBill(settlingFrom(rest.state, bill.customerId));
      }
      return;
    }
    setSettlingBill(settlingFrom(read.state, bill.customerId));
  }

  async function confirmPending(payment: OpenPayment) {
    if (isOffline || (typeof navigator !== "undefined" && !navigator.onLine)) {
      setMessage(
        "No internet. Payments cannot be confirmed until you are back online.",
      );
      return;
    }
    setBusy(true);
    try {
      const confirmed = await confirmUpiPayment({
        paymentId: payment.id,
        amount: seenAmount[payment.id] ?? "",
        utrLast4: confirmUtr[payment.id] ?? "",
        reason: confirmUtr[payment.id]
          ? undefined
          : (confirmReason[payment.id] ?? DEFAULT_NO_UTR_REASON),
      });
      setBusy(false);
      if (
        confirmed.error ||
        !confirmed.result ||
        typeof confirmed.result !== "object"
      ) {
        setMessage(confirmed.error ?? "The UPI payment was not confirmed.");
        return;
      }
      const outcome = confirmed.result as {
        status?: string;
        payments?: OpenPayment[];
      };
      if (!openBill) {
        return;
      }
      const waiting = openBill.waiting.flatMap((bill) => {
        if (!bill.payments.some((row) => row.id === payment.id)) {
          return [bill];
        }
        return outcome.status === "settled"
          ? []
          : [{ ...bill, payments: outcome.payments ?? bill.payments }];
      });
      if (waiting.length > 0) {
        setOpenBill({ ...openBill, waiting });
        setMessage(
          "That UPI payment is confirmed. The bill stays open until every payment is confirmed.",
        );
        return;
      }
      await finishOrder(openBill.billIds, paidTotalPaise, null);
    } catch {
      setBusy(false);
      setMessage(
        "No internet. Payments cannot be confirmed until you are back online.",
      );
    }
  }

  const quotedItems = quote?.lines.filter((line) => line.kind === "item") ?? [];
  const density = menu?.density ?? "photo";
  const showingSaved = lines.length === 0 && savedBill !== null;
  const billTitle = showingSaved
    ? `Bill ${savedBill.billNo}`
    : `Bill #Draft ${draftNo}`;
  const quoteLoading = lines.length > 0 && quotedKey !== quoteKey;
  // The summary may open while the quote loads; only Proceed waits for it.
  const savedBillPayable =
    showingSaved && savedBill.lines.length > 0 && savedBill.totalPaise > 0;
  const canPay =
    !busy &&
    !isOffline &&
    (savedBillPayable || (!showingSaved && lines.length > 0));
  const canProceed = canPay && Boolean(quote) && !quoteLoading;
  latest.current.canPay = canPay;
  latest.current.savedBillOpen = savedBillPayable;
  latest.current.canProceed = canProceed;

  // Step 1 prints the bill, step 2 takes the payment.
  const needsPrint = !settlingBill || settlingBill.print === "needed";
  const keypadBlock = (
    <CheckoutKeypad
      numLockOff={numLockOff}
      enterHint={needsPrint ? "Enter to print the bill" : "Enter to complete"}
      onKey={(key) => {
        const target = activeTarget();
        if (target) {
          keypad(target.index, target.field, key);
        }
      }}
    />
  );

  const freeNonAcTables = groupTablesByFloor(rooms, nonAcTables).flatMap(
    ({ room, tables: roomTables }) =>
      roomTables
        .filter(
          (table) => table.status === "free" || table.status === "reserved",
        )
        .map((table) => ({
          value: table.id,
          label: [
            table.name,
            // Two rooms can each have a table 1.
            nonAcTables.filter((other) => other.name === table.name).length > 1
              ? ` · ${room.name}`
              : "",
            table.status === "reserved" ? " (reserved)" : "",
          ].join(""),
        })),
  );
  const nonAcTableOptions = [
    { value: NO_TABLE, label: "No table" },
    ...freeNonAcTables,
  ];
  const freeTableGroups = groupTablesByFloor(rooms, acTables)
    .map(({ room, tables: roomTables }) => ({
      room,
      options: roomTables
        .filter(
          (table) => table.status === "free" || table.status === "reserved",
        )
        .map((table) => ({
          value: table.id,
          label:
            table.status === "reserved"
              ? `${table.name} (reserved)`
              : table.name,
        })),
    }))
    .filter((group) => group.options.length > 0);
  const freeTableCount = freeTableGroups.reduce(
    (count, group) => count + group.options.length,
    0,
  );
  const blockReason = completeBlockReason({
    isOffline,
    hasOpenShift,
    isSettling: Boolean(settlingBill),
    kind: kindChosen ? checkoutKind : null,
    tableId: tableChosen ? tableId : null,
    hasFreeAcTable: freeTableCount > 0,
    isQuoteReady: settlingBill
      ? settlingBill.print !== "checking"
      : Boolean(quote) && !quoteLoading,
    shortPaise,
    hasPendingUpi: Boolean(openBill),
    isPrinting: needsPrint && !openBill,
    needsChangeReason: Boolean(settlingBill?.needsReason) && !changeReason,
  });
  const payDue = settlingBill
    ? settlingBill.totalPaise
    : quote && !quoteLoading
      ? quote.total_paise
      : null;

  const quickDiscountIds = new Set(topDiscounts.map((rule) => rule.id));
  const otherDiscounts = discounts.filter(
    (rule) => !quickDiscountIds.has(rule.id),
  );
  const showOtherDiscounts =
    moreDiscounts ||
    otherDiscounts.some((rule) => discountIds.includes(rule.id));
  const appliedDiscounts = discounts.filter((rule) =>
    discountIds.includes(rule.id),
  );
  // Asked for this order and not on it yet: waiting, approved or declined.
  const askedDiscounts = discounts.flatMap((rule) => {
    const state = discountIds.includes(rule.id) ? null : askState(rule);
    return state === null || state === "ask" ? [] : [{ rule, state }];
  });

  function discountChoice(rule: RegisterDiscount) {
    const selected = discountIds.includes(rule.id);
    const state = selected ? null : askState(rule);
    return (
      <Button
        key={rule.id}
        isDisabled={state === "pending"}
        label={[
          rule.name,
          state ? requestNote[state] : null,
          selected ? "selected" : null,
        ]
          .filter(Boolean)
          .join(", ")}
        icon={
          selected ? <Icon icon="check" size="sm" aria-hidden /> : undefined
        }
        variant={selected ? "primary" : "secondary"}
        onClick={() => toggleDiscount(rule)}
      />
    );
  }

  const loadSavedBill = useCallback(
    async (bill: {
      id: string;
      billNo: string;
      totalPaise: number;
    }): Promise<TabSavedBill | null> => {
      const db = createClient();
      const linesResult = await db
        .from("bill_lines")
        .select(
          "item_name, variant_name, qty, note, pre_tax_paise, menu_item_id, kind, sort_order",
        )
        .eq("bill_id", bill.id)
        .order("sort_order");
      if (linesResult.error) {
        setMessage(linesResult.error.message);
        return null;
      }
      return {
        id: bill.id,
        billNo: bill.billNo,
        totalPaise: bill.totalPaise,
        lines: (linesResult.data ?? [])
          .filter((line) => line.kind === "item")
          .map((line, index) => ({
            key: `${bill.id}-${index}`,
            itemName: line.item_name,
            variantName: line.variant_name,
            qty: line.qty,
            note: line.note ?? "",
            preTaxPaise: line.pre_tax_paise,
            imageUrl:
              items.find((item) => item.id === line.menu_item_id)?.imageUrl ??
              null,
          })),
      };
    },
    [items],
  );

  const viewOpenBill = useCallback(
    async (bill: RegisterOpenBill): Promise<boolean> => {
      if (lines.length > 0) {
        setMessage("Hold or clear this order before opening another bill.");
        return false;
      }
      const loaded = await loadSavedBill({
        id: bill.id,
        billNo: bill.billNo,
        totalPaise: bill.totalPaise,
      });
      if (!loaded) {
        return false;
      }
      setSavedBill(loaded);
      setMessage(null);
      return true;
    },
    [lines.length, loadSavedBill],
  );

  const openBillRequestTab = useCallback(
    async (request: BillRequestOpen) => {
      if (handledBillRequests.current.has(request.requestId)) {
        return;
      }
      handledBillRequests.current.add(request.requestId);

      if (editing) {
        // Seen again on the next change, once the edit is done.
        handledBillRequests.current.delete(request.requestId);
        return;
      }
      const already = tabsView.tabs.find(
        (tab) => tab.savedBill?.id === request.billId,
      );
      if (already) {
        if (!checkoutOpen) {
          const next = switchTab(tabsWithPlace(), already.id);
          setTabs(next);
          loadTab(activeTab(next));
        }
        setInfoNotice(
          `Bill requested · Table ${request.tableName} · ${request.billNo}`,
        );
        return;
      }

      const loaded = await loadSavedBill({
        id: request.billId,
        billNo: request.billNo,
        totalPaise: request.totalPaise,
      });
      if (!loaded) {
        return;
      }
      const label = `Table ${request.tableName}`;
      const busyElsewhere =
        checkoutOpen || receiptOpen || lines.length > 0 || savedBill !== null;

      if (busyElsewhere) {
        if (tabsView.tabs.length >= MAX_TABS) {
          setInfoNotice(
            `Bill requested for ${label} (${request.billNo}) — open Requests; no free order tab.`,
          );
          return;
        }
        const id = crypto.randomUUID();
        const next = updateTab(createBackgroundTab(tabsWithPlace(), id), id, {
          savedBill: loaded,
          label,
        });
        setTabs(next);
        setInfoNotice(
          `Bill requested · ${label} · ${request.billNo} — new tab ready`,
        );
        return;
      }

      // Idle empty register: show the bill on the current tab.
      setTabs(updateActive(tabs, { savedBill: loaded, label }));
      setSavedBill(loaded);
      setLines([]);
      setDiscountIds([]);
      setOrderNote("");
      setCustomer(null);
      setQuote(null);
      setInfoNotice(`Bill requested · ${label} · ${request.billNo}`);
    },
    // tabsWithPlace / loadTab close over working state; keep deps tight.
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [
      checkoutOpen,
      editing,
      lines.length,
      loadSavedBill,
      receiptOpen,
      savedBill,
      tabs,
      tabsView.tabs,
    ],
  );

  const beginSettlement = useCallback(
    (bill: RegisterOpenBill): boolean => {
      if (!hasOpenShift) {
        setShiftAlertOpen(true);
        return false;
      }
      setSettlingBill({
        id: bill.id,
        billNo: bill.billNo,
        totalPaise: bill.totalPaise,
        bills: [bill],
        print: "checking",
        needsReason: false,
        customerId: null,
      });
      setPrintProblem(null);
      clearChangeReason();
      // Was it printed already, and is that paper still right?
      void loadPrintState([bill.id])
        .catch(() => ({ state: null, error: "No internet. Try again." }))
        .then(({ state, error }) => {
          const isOpen = state?.bills[0]?.status === "open";
          setSettlingBill((current) => {
            if (current?.id !== bill.id) {
              return current;
            }
            return state && isOpen
              ? settlingFrom(state, null)
              : { ...current, print: "needed" };
          });
          if (!state || !isOpen) {
            setMessage(
              state ? "That bill is no longer open." : (error ?? null),
            );
          }
        });
      // Same first step as a new checkout: Cash is chosen and the amount
      // keypad is on screen. An empty payment list only looks like Cash.
      setPayments([emptyPayRow("cash")]);
      setActiveAmount({ index: 0, field: "tender" });
      setCheckoutStep("pay");
      setMessage(null);
      requestAnimationFrame(() => cashReceivedRef.current?.focus());
      return true;
    },
    [hasOpenShift],
  );

  latest.current.settleOpenBill = () => {
    if (
      !savedBill ||
      savedBill.lines.length === 0 ||
      savedBill.totalPaise <= 0
    ) {
      return;
    }
    beginSettlement({
      id: savedBill.id,
      billNo: savedBill.billNo,
      totalPaise: savedBill.totalPaise,
    });
  };

  useEffect(() => {
    if (!cartHydrated) {
      return;
    }
    const requestedId = settleBillId ?? openBillId;
    if (!requestedId) {
      handledSettleBillId.current = null;
      return;
    }
    if (handledSettleBillId.current === requestedId) {
      return;
    }
    handledSettleBillId.current = requestedId;

    async function openRequestedBill() {
      const bill = openBills.find((row) => row.id === requestedId);
      if (!bill) {
        setMessage("That bill is no longer open.");
        return;
      }
      const opened = await viewOpenBill(bill);
      if (
        opened &&
        settleBillId &&
        handledSettleBillId.current === settleBillId
      ) {
        beginSettlement(bill);
      }
    }

    void openRequestedBill();
  }, [
    beginSettlement,
    cartHydrated,
    openBillId,
    openBills,
    settleBillId,
    viewOpenBill,
  ]);

  return (
    <VStack gap={3} className="pos-root">
      <ArrivalKotPrinter
        enabled={printCounterKot && !TILL_PRINTS_KOTS}
        paused={checkoutOpen || receiptOpen}
        receiptCols={48}
        onMessage={setMessage}
      />
      <BillRequestOpener
        restaurantId={restaurantId}
        onRequest={(request) => {
          void openBillRequestTab(request);
        }}
      />
      {message ? (
        <Banner status="error" title={message} collapsible={false} />
      ) : null}
      {editing ? (
        <VStack gap={2} className="pos-bill-edit" aria-live="polite">
          <Banner
            status="warning"
            title={`Editing bill ${editing.billNo} (revision ${editing.revisionNo}). Bill number and token stay the same.`}
            collapsible={false}
          />
          <HStack gap={2} vAlign="end" wrap="wrap">
            <Selector
              label="Why is the bill changed?"
              placeholder="Choose a reason"
              options={EDIT_REASONS.map((reason) => ({
                value: reason.value,
                label: reason.label,
              }))}
              value={editing.reasonCode ?? undefined}
              onChange={(value) =>
                setEditing((current) =>
                  current ? { ...current, reasonCode: value ?? null } : current,
                )
              }
            />
            {editing.reasonCode === "other" ? (
              <TextInput
                autoComplete="off"
                label="What happened"
                value={editing.reasonOther}
                onChange={(value) =>
                  setEditing((current) =>
                    current ? { ...current, reasonOther: value } : current,
                  )
                }
              />
            ) : null}
            <Button
              label="Save and print"
              variant="primary"
              isLoading={busy}
              isDisabled={
                busy ||
                isOffline ||
                lines.length === 0 ||
                editReasonText(editing.reasonCode, editing.reasonOther) === null
              }
              onClick={() => void saveEdit()}
            />
            <Button
              label="Cancel"
              variant="secondary"
              isDisabled={busy}
              onClick={cancelEdit}
            />
          </HStack>
        </VStack>
      ) : null}
      {infoNotice ? (
        <Banner
          status="info"
          title={infoNotice}
          collapsible={false}
          isDismissable
          onDismiss={() => setInfoNotice(null)}
        />
      ) : null}
      {isOffline ? (
        <Banner
          status="warning"
          title="Offline — Continue and Pay are disabled until the internet returns. Your open orders stay on this computer."
          collapsible={false}
        />
      ) : null}
      {hasOpenShift ? null : (
        <Banner
          status="warning"
          title="Open a shift before settling."
          collapsible={false}
          endContent={
            <Button
              label="Open shift"
              as={Link}
              href="/shifts"
              variant="secondary"
              size="sm"
            />
          }
        />
      )}
      <WorkspaceTabs
        tabs={tabsView.tabs}
        activeId={tabsView.activeId}
        onSwitch={switchOrderTab}
        onNew={newOrderTab}
        onClose={requestCloseTab}
        onCloseOthers={requestCloseOthers}
      />
      <HStack gap={3} vAlign="start" width="100%" className="pos-screen">
        <RegisterCatalog
          categories={categories}
          items={items}
          visible={visible}
          categoryId={categoryId}
          density={density}
          columns={billOpen ? 3 : 4}
          onCategory={(next) => {
            setCategoryId(next);
            setSearch("");
          }}
          onToggleDensity={
            menu
              ? () =>
                  menu.setDensity(
                    menu.density === "photo" ? "compact" : "photo",
                  )
              : null
          }
          priceLabel={(item) =>
            formatRupees(item.priceByOrder[orderType] ?? item.fallbackPrice)
          }
          onAdd={chooseItem}
          quantities={quantities}
          highlightedId={highlightedId}
          flash={flash}
          onLeaveGrid={clearSearchBox}
        />
        {billOpen ? (
          <OrderPanel
            billTitle={billTitle}
            lines={lines}
            quotedItems={quotedItems}
            savedBill={savedBill}
            quote={quote}
            quoteLoading={quoteLoading}
            onGuest={() => {
              setGuestOpen(true);
            }}
            onFloorMap={() => setFloorOpen(true)}
            onUnpaid={() => setUnpaidOpen(true)}
            canPay={canPay}
            onReset={() => {
              setLines([]);
              setDiscountIds([]);
              setOrderNote("");
              setQuote(null);
            }}
            onHide={() => setBillOpen(false)}
            onDecrease={(key) =>
              setLines((current) =>
                current.flatMap((item) => {
                  if (item.key !== key) {
                    return [item];
                  }
                  return item.qty <= 1 ? [] : [{ ...item, qty: item.qty - 1 }];
                }),
              )
            }
            onIncrease={(key) =>
              setLines((current) =>
                current.map((item) =>
                  item.key === key
                    ? { ...item, qty: Math.min(999, item.qty + 1) }
                    : item,
                ),
              )
            }
            onSetQty={(key, qty) =>
              setLines((current) =>
                current.map((item) =>
                  item.key === key ? { ...item, qty } : item,
                ),
              )
            }
            onRemove={(key) =>
              setLines((current) => current.filter((item) => item.key !== key))
            }
            onContinue={() => {
              if (savedBillPayable && savedBill) {
                beginSettlement({
                  id: savedBill.id,
                  billNo: savedBill.billNo,
                  totalPaise: savedBill.totalPaise,
                });
                return;
              }
              openCheckout();
            }}
          />
        ) : (
          <Button
            label="Show bill"
            tooltip="Show bill"
            icon={<Icon icon="chevronRight" />}
            isIconOnly
            variant="primary"
            size="lg"
            onClick={() => setBillOpen(true)}
          />
        )}
      </HStack>
      <AppDialog
        isOpen={shiftAlertOpen}
        onOpenChange={setShiftAlertOpen}
        title="Open a shift first"
        bodyLabel="Open shift required"
        footer={
          <HStack gap={2} justify="end">
            <Button
              label="Cancel"
              variant="secondary"
              onClick={() => setShiftAlertOpen(false)}
            />
            <Button
              label="Open shift"
              as={Link}
              href="/shifts"
              variant="primary"
              onClick={() => setShiftAlertOpen(false)}
            />
          </HStack>
        }
      >
        <VStack gap={3}>
          <Banner
            status="warning"
            title="Open a cashier shift before making a bill."
            collapsible={false}
          />
          <Text type="body">
            Start a shift on this terminal first, then return to complete and
            settle your orders.
          </Text>
        </VStack>
      </AppDialog>
      <AppDialog
        isOpen={guestOpen}
        onOpenChange={setGuestOpen}
        title="Guest"
        bodyLabel="Guest details"
        footer={
          <Button
            label="Done"
            variant="primary"
            onClick={() => setGuestOpen(false)}
          />
        }
      >
        {guestOpen ? (
          <>
            <VStack gap={3}>
              {orderType === "dine_in" ? (
                <Selector
                  label="Table"
                  options={buildGroupedTableOptions(
                    rooms,
                    acTables,
                    (table, room) => {
                      const statusLabel =
                        table.status === "bill_requested"
                          ? "Bill requested"
                          : table.status === "occupied"
                            ? "Occupied"
                            : table.status === "reserved"
                              ? "Reserved"
                              : "Free";
                      const selectable =
                        table.status === "free" || table.status === "reserved";
                      return {
                        label: `${table.name} · ${room.name}, ${statusLabel}`,
                        disabled: !selectable,
                      };
                    },
                  )}
                  value={tableId ?? undefined}
                  onChange={(value) => chooseTable(value)}
                />
              ) : (
                <Text>No table for {orderLabel[orderType]}.</Text>
              )}
              <TextInput
                autoComplete="off"
                label="Order note"
                value={orderNote}
                onChange={setOrderNote}
                isOptional
              />
            </VStack>
          </>
        ) : null}
      </AppDialog>
      <AppDialog
        isOpen={draft !== null}
        onOpenChange={(isOpen) => {
          if (!isOpen) {
            setDraft(null);
          }
        }}
        title={draft ? draft.item.name : "Item"}
        footer={
          draft ? (
            <>
              <Button label="Cancel" onClick={() => setDraft(null)} />
              <Button
                label="Add to bill"
                variant="primary"
                onClick={confirmDraft}
              />
            </>
          ) : null
        }
      >
        {draft ? (
          <VStack gap={3}>
            {(draft.item.variants.length > 1 ? draft.item.variants : []).map(
              (variant) => (
                <Button
                  key={variant.id}
                  label={
                    variant.id === draft.variantId
                      ? `${variant.name}, selected`
                      : variant.name
                  }
                  variant={
                    variant.id === draft.variantId ? "primary" : "secondary"
                  }
                  onClick={() => setDraft({ ...draft, variantId: variant.id })}
                />
              ),
            )}
            {draft.item.groups.map((group) => (
              <VStack key={group.id} gap={1}>
                <Text>
                  {group.name}. Choose {group.min} to {group.max}.
                </Text>
                {group.addons.map((addon) => {
                  const selected = draft.addonIds.includes(addon.id);
                  return (
                    <Button
                      key={addon.id}
                      label={selected ? `${addon.name}, selected` : addon.name}
                      variant={selected ? "primary" : "secondary"}
                      onClick={() => {
                        setDraft((current) => {
                          if (!current) {
                            return current;
                          }
                          const next = selected
                            ? current.addonIds.filter((id) => id !== addon.id)
                            : [...current.addonIds, addon.id];
                          return { ...current, addonIds: next };
                        });
                      }}
                    />
                  );
                })}
              </VStack>
            ))}
            <TextInput
              autoComplete="off"
              label="Item note"
              value={draft.note}
              onChange={(value) => setDraft({ ...draft, note: value })}
              isOptional
            />
          </VStack>
        ) : null}
      </AppDialog>

      <AppDialog
        isOpen={discountOpen}
        onOpenChange={(open) => {
          if (!open) {
            closeDiscountPicker();
          }
        }}
        title="Discount"
      >
        <VStack gap={2}>
          {discounts.length === 0 ? <Text>No discounts.</Text> : null}
          {topDiscounts.map(discountChoice)}
          {showOtherDiscounts ? (
            otherDiscounts.map(discountChoice)
          ) : otherDiscounts.length > 0 ? (
            <Button
              label="More"
              variant="ghost"
              onClick={() => setMoreDiscounts(true)}
            />
          ) : null}
          {askRule ? (
            <VStack gap={2}>
              {message ? (
                <Banner status="error" title={message} collapsible={false} />
              ) : null}
              <HStack gap={1} vAlign="end" width="100%">
                <TextInput
                  autoComplete="off"
                  ref={askInputRef}
                  label={`Why ${askRule.name}?`}
                  value={askReason}
                  onChange={setAskReason}
                />
                <Button
                  label="Ask a manager"
                  size="sm"
                  variant="primary"
                  isDisabled={busy || !quote || askReason.trim().length === 0}
                  onClick={sendDiscountRequest}
                />
                <Button
                  label="Cancel"
                  size="sm"
                  variant="secondary"
                  onClick={closeDiscountRequest}
                />
              </HStack>
              <Text type="supporting">
                An owner or manager answers under Notifications on their own
                sign-in. You can serve the next guest in a new tab.
              </Text>
            </VStack>
          ) : null}
        </VStack>
      </AppDialog>

      <AlertDialog
        isOpen={closingTabId !== null}
        onOpenChange={(open) => {
          if (!open) {
            setClosingTabId(null);
          }
        }}
        title={`Close ${(() => {
          const tab = tabsView.tabs.find((item) => item.id === closingTabId);
          return tab ? tabTitle(tab) : "this order";
        })()}?`}
        description="Its items will be removed from this computer. Nothing is billed."
        actionLabel="Close order"
        onAction={() => {
          if (closingTabId) {
            closeOrderTab(closingTabId);
          }
        }}
      />

      <AlertDialog
        isOpen={closingOthersOf !== null}
        onOpenChange={(open) => {
          if (!open) {
            setClosingOthersOf(null);
          }
        }}
        title="Close the other orders?"
        description={`${
          closingOthersOf
            ? otherTabsWithItems(tabsView, closingOthersOf).length
            : 0
        } of them still have items. They will be removed from this computer. Nothing is billed.`}
        actionLabel="Close others"
        onAction={() => {
          if (closingOthersOf) {
            closeOthers(closingOthersOf);
          }
        }}
      />

      <Dialog
        isOpen={checkoutOpen}
        onOpenChange={(open) => {
          // Escape. It also forgets a bill waiting for UPI, as it did before
          // each dialog closed itself.
          if (!open) {
            closeCheckout();
            setOpenBill(null);
          }
        }}
        purpose="form"
        width="min(85vw, 1680px)"
        maxHeight="min(92dvh, 820px)"
        padding={0}
      >
        {checkoutStep ? (
          <VStack
            gap={0}
            className="pos-checkout"
            tabIndex={-1}
            onKeyDown={onCheckoutKeyDown}
          >
            <VStack gap={2} className="pos-checkout-head">
              <DialogHeader
                title={
                  settlingBill
                    ? `Settle bill ${settlingBill.billNo}`
                    : "Checkout"
                }
                onOpenChange={closeCheckout}
              />
              {isOffline ? (
                <Banner
                  status="warning"
                  title="No internet. Payments cannot be saved while offline."
                  collapsible={false}
                />
              ) : null}
              {message ? (
                <Banner status="error" title={message} collapsible={false} />
              ) : null}
              {printProblem ? (
                <Banner
                  status="warning"
                  title={`The bill did not print. ${printProblem}`}
                  description="You can still take the payment. It is logged as not printed."
                  collapsible={false}
                />
              ) : null}
              {settlingBill?.needsReason ? (
                <Banner
                  status="warning"
                  title="The total changed after this bill was printed."
                  description={
                    needsPrint
                      ? "Print it again, then say why it changed."
                      : "Say why it changed. It is logged with your name."
                  }
                  collapsible={false}
                />
              ) : null}
            </VStack>

            <Grid columns={3} gap={6} className="pos-checkout-grid">
              {/* 1. Bill summary: items, discount, totals pinned below. */}
              <VStack gap={2} className="pos-checkout-col pos-checkout-summary">
                <Heading level={3} className="pos-checkout-heading">
                  Bill summary
                </Heading>
                <VStack
                  gap={1}
                  className={
                    lines.length > 8
                      ? "pos-review-items is-scrollable"
                      : "pos-review-items"
                  }
                  role="group"
                  aria-label="Bill items"
                  tabIndex={lines.length > 8 ? 0 : undefined}
                >
                  {settlingBill ? (
                    <Text type="supporting">
                      {settlingBill.print === "printed"
                        ? `Bill ${settlingBill.billNo} is printed. Take the payment.`
                        : `Bill ${settlingBill.billNo} is saved and not paid yet.`}
                    </Text>
                  ) : (
                    lines.map((line, index) => {
                      const priced = quotedItems[index];
                      const variantName = variantLabel(
                        priced?.variant_name || line.variantName,
                      );
                      return (
                        <HStack
                          key={line.key}
                          gap={2}
                          hAlign="between"
                          width="100%"
                          className="pos-row"
                        >
                          <Text>
                            {priced?.item_name || line.itemName}
                            {variantName ? `, ${variantName}` : ""} × {line.qty}
                          </Text>
                          <Text hasTabularNumbers>
                            {priced?.pre_tax_paise !== undefined &&
                            !quoteLoading
                              ? formatRupees(priced.pre_tax_paise)
                              : "…"}
                          </Text>
                        </HStack>
                      );
                    })
                  )}
                </VStack>
                {settlingBill ? null : (
                  <HStack
                    gap={2}
                    vAlign="center"
                    hAlign="between"
                    width="100%"
                    className="pos-row"
                  >
                    <Text>
                      Discount:{" "}
                      {appliedDiscounts.length > 0
                        ? appliedDiscounts.map((rule) => rule.name).join(", ")
                        : "None"}
                    </Text>
                    <Button
                      label="Change discount (F4)"
                      variant="secondary"
                      size="sm"
                      onClick={openDiscountPicker}
                    >
                      Change
                    </Button>
                  </HStack>
                )}
                {settlingBill
                  ? null
                  : askedDiscounts.map(({ rule, state }) => (
                      <HStack
                        key={rule.id}
                        gap={2}
                        vAlign="center"
                        hAlign="between"
                        width="100%"
                        className="pos-row"
                        aria-live="polite"
                      >
                        <Text>
                          {rule.name}: {requestNote[state]}
                        </Text>
                        {state === "approved" ? (
                          <Button
                            label={`Add ${rule.name}`}
                            variant="primary"
                            size="sm"
                            onClick={() => toggleDiscount(rule)}
                          >
                            Add
                          </Button>
                        ) : null}
                      </HStack>
                    ))}
                {settlingBill ? (
                  <HStack
                    hAlign="between"
                    vAlign="center"
                    width="100%"
                    className="pos-row pos-total"
                  >
                    <Text className="pos-total-label">Total</Text>
                    <Text className="pos-total-amount" hasTabularNumbers>
                      {formatRupees(settlingBill.totalPaise)}
                    </Text>
                  </HStack>
                ) : quote ? (
                  <VStack gap={1} className="pos-summary">
                    <HStack hAlign="between" width="100%" className="pos-row">
                      <Text>Subtotal</Text>
                      <Text hasTabularNumbers>
                        {formatRupees(quote.subtotal_paise)}
                      </Text>
                    </HStack>
                    <HStack hAlign="between" width="100%" className="pos-row">
                      <Text>Discount</Text>
                      <Text hasTabularNumbers>
                        {quote.discount_paise > 0
                          ? `−${formatRupees(quote.discount_paise)}`
                          : formatRupees(quote.discount_paise)}
                      </Text>
                    </HStack>
                    {quote.tax_breakup.cgst_paise !== 0 ? (
                      <HStack hAlign="between" width="100%" className="pos-row">
                        <Text>CGST</Text>
                        <Text hasTabularNumbers>
                          {formatRupees(quote.tax_breakup.cgst_paise)}
                        </Text>
                      </HStack>
                    ) : null}
                    {quote.tax_breakup.sgst_paise !== 0 ? (
                      <HStack hAlign="between" width="100%" className="pos-row">
                        <Text>SGST</Text>
                        <Text hasTabularNumbers>
                          {formatRupees(quote.tax_breakup.sgst_paise)}
                        </Text>
                      </HStack>
                    ) : null}
                    {quote.tax_breakup.igst_paise !== 0 ? (
                      <HStack hAlign="between" width="100%" className="pos-row">
                        <Text>IGST</Text>
                        <Text hasTabularNumbers>
                          {formatRupees(quote.tax_breakup.igst_paise)}
                        </Text>
                      </HStack>
                    ) : null}
                    <HStack hAlign="between" width="100%" className="pos-row">
                      <Text>Round-off</Text>
                      <Text hasTabularNumbers>
                        {formatRupees(quote.round_off_paise)}
                      </Text>
                    </HStack>
                    <HStack
                      hAlign="between"
                      vAlign="center"
                      width="100%"
                      className="pos-row pos-total"
                    >
                      <Text className="pos-total-label">Total</Text>
                      <Text className="pos-total-amount" hasTabularNumbers>
                        {quoteLoading
                          ? "Updating…"
                          : formatRupees(quote.total_paise)}
                      </Text>
                    </HStack>
                  </VStack>
                ) : (
                  <Text type="supporting" className="pos-summary">
                    {quoteLoading
                      ? "Loading the total…"
                      : "The total is not available."}
                  </Text>
                )}
              </VStack>

              {/* 2. Order details: order type, table, customer. */}
              <VStack gap={3} className="pos-checkout-col pos-checkout-details">
                <Heading level={3} className="pos-checkout-heading">
                  Order details
                </Heading>
                {settlingBill ? null : (
                  <VStack gap={1}>
                    <Text className="pos-field-label">Order type</Text>
                    <ChoiceButtons
                      label="Order type"
                      size="pos"
                      isFill
                      value={kindChosen ? checkoutKind : ""}
                      isClearable
                      onChange={(value) =>
                        selectKind(value as CheckoutKind | "")
                      }
                      options={kindOptions}
                      className="pos-kind-choices"
                    />
                    {!kindChosen ? (
                      <Text className="pos-field-error" role="status">
                        Order type is required
                      </Text>
                    ) : null}
                  </VStack>
                )}
                {!settlingBill && kindChosen && checkoutKind === "ac" ? (
                  <VStack gap={1}>
                    <Text className="pos-field-label">Table</Text>
                    {freeTableCount === 0 ? (
                      <Text className="pos-helper" role="status">
                        No free AC table
                      </Text>
                    ) : freeTableCount > TABLE_BUTTON_LIMIT ? (
                      <Selector
                        label="Table"
                        isLabelHidden
                        options={buildGroupedTableOptions(
                          rooms,
                          acTables,
                          (table, room) => {
                            const selectable =
                              table.status === "free" ||
                              table.status === "reserved";
                            return {
                              label: `${table.name} · ${room.name}, ${
                                selectable
                                  ? table.status === "reserved"
                                    ? "Reserved"
                                    : "Free"
                                  : "In use"
                              }`,
                              disabled: !selectable,
                            };
                          },
                        )}
                        value={tableChosen ? (tableId ?? undefined) : undefined}
                        onChange={(value) => chooseTable(value)}
                      />
                    ) : (
                      freeTableGroups.map((group) => (
                        <VStack key={group.room.id} gap={1}>
                          <Text className="pos-helper">{group.room.name}</Text>
                          <ChoiceButtons
                            label={`Table in ${group.room.name}`}
                            value={tableChosen ? (tableId ?? "") : ""}
                            onChange={(value) => chooseTable(value)}
                            options={group.options}
                            className="pos-table-choices"
                          />
                        </VStack>
                      ))
                    )}
                  </VStack>
                ) : !settlingBill && kindChosen && checkoutKind === "non_ac" ? (
                  freeNonAcTables.length === 0 ? (
                    <Text className="pos-helper">Non-AC: no table needed.</Text>
                  ) : (
                    <VStack gap={1}>
                      <Text className="pos-field-label">Table (optional)</Text>
                      {freeNonAcTables.length > TABLE_BUTTON_LIMIT ? (
                        <Selector
                          label="Non-AC table"
                          isLabelHidden
                          options={nonAcTableOptions}
                          value={tableId ?? NO_TABLE}
                          onChange={(value) =>
                            chooseTable(value === NO_TABLE ? null : value)
                          }
                        />
                      ) : (
                        <ChoiceButtons
                          label="Non-AC table"
                          value={tableId ?? NO_TABLE}
                          onChange={(value) =>
                            chooseTable(value === NO_TABLE ? null : value)
                          }
                          options={nonAcTableOptions}
                          className="pos-table-choices has-none"
                        />
                      )}
                    </VStack>
                  )
                ) : null}
                <CustomerFields
                  name={customerName}
                  phone={customerPhone}
                  selected={customer}
                  onNameChange={setCustomerName}
                  onPhoneChange={setCustomerPhone}
                  onSelect={setCustomer}
                />
              </VStack>

              {/* 3. Payment: amount due, method, amount received, keypad. */}
              <VStack gap={2} className="pos-checkout-col pos-checkout-pay">
                <VStack
                  gap={0}
                  className={
                    payments.length === 2
                      ? "pos-pay-total is-compact"
                      : "pos-pay-total"
                  }
                >
                  <Text className="pos-pay-total-label">Payable amount</Text>
                  <Text className="pos-payable" hasTabularNumbers>
                    {payDue !== null ? formatPaise(payDue) : "—"}
                  </Text>
                </VStack>

                <VStack gap={1}>
                  <Text className="pos-field-label">Payment method</Text>
                  <VStack gap={2} width="100%" className="pos-method-row">
                    {payments.length === 2 ? (
                      <Text className="pos-helper pos-method-split-note">
                        Two payments, below
                      </Text>
                    ) : (
                      <ChoiceButtons
                        label="Payment method"
                        size="pos"
                        isFill
                        value={payments[0]?.method ?? "cash"}
                        onChange={(value) =>
                          chooseMethod(value as TenderMethod)
                        }
                        options={(["cash", "upi", "card"] as const).map(
                          (method) => ({
                            value: method,
                            label: tenderMethodLabel[method],
                          }),
                        )}
                        className="pos-method-choices"
                      />
                    )}
                    <ToggleButton
                      label="Split payment"
                      isPressed={payments.length === 2}
                      onPressedChange={(on) => setSplit(on)}
                      pressedIcon={<Icon icon="check" size="sm" aria-hidden />}
                      className="pos-split-toggle"
                    >
                      Split payment
                    </ToggleButton>
                  </VStack>
                </VStack>

                <VStack gap={2} className="pos-pay-details">
                  {payments.length === 2 ? (
                    <VStack gap={2} aria-label="Split payment">
                      {payments.map((row, index) => {
                        const method =
                          tenderMethodLabel[row.method as TenderMethod] ??
                          row.method;
                        return (
                          <VStack
                            key={index}
                            gap={2}
                            className={
                              activeAmount.index === index
                                ? "pos-split-row pos-amount-active"
                                : "pos-split-row"
                            }
                          >
                            <ChoiceButtons
                              label={`Payment ${index + 1} method`}
                              isFill
                              value={row.method}
                              onChange={(value) =>
                                setRowMethod(index, value as TenderMethod)
                              }
                              options={(["cash", "upi", "card"] as const).map(
                                (choice) => ({
                                  value: choice,
                                  label: tenderMethodLabel[choice],
                                }),
                              )}
                              className="pos-split-methods"
                            />
                            {index === 0 ? (
                              <TextInput
                                autoComplete="off"
                                ref={cashAmountRef}
                                label={`${method} amount`}
                                placeholder={`${method} amount`}
                                value={row.amount}
                                inputMode="decimal"
                                onFocus={() =>
                                  setActiveAmount({
                                    index: 0,
                                    field: "amount",
                                  })
                                }
                                onChange={(value) =>
                                  updateRow(0, { amount: value })
                                }
                              />
                            ) : (
                              <HStack
                                hAlign="between"
                                vAlign="center"
                                width="100%"
                                className="pos-row pos-split-rest"
                              >
                                <Text>Rest by {method}</Text>
                                <Text hasTabularNumbers>
                                  {splitAmount !== null
                                    ? formatPaise(splitAmount)
                                    : "—"}
                                </Text>
                              </HStack>
                            )}
                            {row.method === "cash" ? (
                              <TextInput
                                autoComplete="off"
                                ref={cashReceivedRef}
                                label="Cash received"
                                placeholder="Cash received (exact if empty)"
                                value={row.tender}
                                inputMode="decimal"
                                onFocus={() =>
                                  setActiveAmount({ index, field: "tender" })
                                }
                                onChange={(value) =>
                                  updateRow(index, { tender: value })
                                }
                              />
                            ) : null}
                          </VStack>
                        );
                      })}
                    </VStack>
                  ) : payments[0]?.method === "cash" ? (
                    <VStack gap={2}>
                      <TextInput
                        autoComplete="off"
                        ref={cashReceivedRef}
                        label="Amount received"
                        value={payments[0].tender}
                        inputMode="decimal"
                        onFocus={() =>
                          setActiveAmount({ index: 0, field: "tender" })
                        }
                        placeholder="Exact cash if empty"
                        onChange={(value) => updateRow(0, { tender: value })}
                        isOptional
                      />
                      <HStack
                        gap={2}
                        wrap="wrap"
                        aria-label="Quick cash amounts"
                      >
                        <Button
                          label="Exact"
                          variant="secondary"
                          size="sm"
                          className="pos-chip"
                          isDisabled={payDue === null}
                          onClick={() => {
                            if (payDue !== null) {
                              updateRow(0, { tender: paiseInput(payDue) });
                            }
                          }}
                        />
                        {quickCash.map((button) => (
                          <Button
                            key={button.label}
                            label={button.label}
                            variant="secondary"
                            size="sm"
                            className="pos-chip"
                            onClick={() =>
                              updateRow(0, {
                                tender: paiseInput(button.paise),
                              })
                            }
                          />
                        ))}
                      </HStack>
                    </VStack>
                  ) : null}

                  {payments.map((row, index) =>
                    row.method === "upi" ? (
                      <VStack key={`upi-${index}`} gap={1}>
                        {upiChannels.length > 1 ? (
                          <Selector
                            label="UPI account"
                            options={upiChannels.map((channel) => ({
                              value: channel.id,
                              label: channel.label,
                            }))}
                            value={row.channelId ?? undefined}
                            onChange={(value) =>
                              updateRow(index, { channelId: value })
                            }
                          />
                        ) : null}
                        <HStack
                          gap={2}
                          vAlign="start"
                          width="100%"
                          className="pos-upi-fields"
                        >
                          <TextInput
                            autoComplete="off"
                            label="UTR, last 4"
                            value={row.utrLast4}
                            inputMode="numeric"
                            onChange={(value) =>
                              updateRow(index, { utrLast4: value })
                            }
                            isOptional
                          />
                          {row.utrLast4 ? null : (
                            <Selector
                              label="Why no UTR?"
                              options={noUtrReasons.map((reason) => ({
                                value: reason.value,
                                label: reason.label,
                              }))}
                              value={row.noUtrChoice}
                              onChange={(value) =>
                                updateRow(index, {
                                  noUtrChoice: value ?? DEFAULT_NO_UTR_REASON,
                                })
                              }
                            />
                          )}
                        </HStack>
                        {!row.utrLast4 && row.noUtrChoice === NO_UTR_OTHER ? (
                          <TextInput
                            autoComplete="off"
                            label="What happened"
                            value={row.noUtrOther}
                            onChange={(value) =>
                              updateRow(index, { noUtrOther: value })
                            }
                          />
                        ) : null}
                        {payments.length === 2 ? null : (
                          <Text className="pos-helper">
                            {row.utrLast4
                              ? "UTR from the merchant app."
                              : "No UTR: the payment is marked confirmed without UTR, with your name and this reason."}
                          </Text>
                        )}
                      </VStack>
                    ) : row.method === "card" ? (
                      <TextInput
                        autoComplete="off"
                        key={`card-${index}`}
                        label="Card reference"
                        value={row.reference}
                        onChange={(value) =>
                          updateRow(index, { reference: value })
                        }
                        isOptional
                      />
                    ) : null,
                  )}
                  {payments.length === 2 &&
                  remainder !== null &&
                  remainder > 0 ? (
                    <HStack
                      hAlign="between"
                      width="100%"
                      className="pos-row pos-remaining-row"
                    >
                      <Text weight="bold">Remaining</Text>
                      <Text weight="bold" hasTabularNumbers>
                        {formatPaise(remainder)}
                      </Text>
                    </HStack>
                  ) : null}
                </VStack>

                {settlingBill?.needsReason && !needsPrint ? (
                  <VStack gap={1}>
                    <Selector
                      label="Why did the bill change?"
                      placeholder="Choose a reason"
                      options={printChangeReasons.map((reason) => ({
                        value: reason.value,
                        label: reason.label,
                      }))}
                      value={changeChoice ?? undefined}
                      onChange={setChangeChoice}
                    />
                    {changeChoice === PRINT_CHANGE_OTHER ? (
                      <TextInput
                        autoComplete="off"
                        label="What happened"
                        value={changeOther}
                        onChange={setChangeOther}
                      />
                    ) : null}
                  </VStack>
                ) : null}

                {openBill ? (
                  // The rare UPI confirmation keeps its own scroll so the
                  // QR and the confirm fields stay reachable on short screens.
                  <VStack gap={2} className="pos-pending-upi">
                    {openBill.waiting
                      .flatMap((bill) =>
                        bill.payments.map((payment) => ({
                          ...payment,
                          billNo: bill.billNo,
                        })),
                      )
                      .filter((payment) => payment.status === "pending")
                      .map((payment) => (
                        <VStack key={payment.id} gap={2}>
                          <Text>
                            {payment.channel_label ?? "UPI"}{" "}
                            {formatPaise(payment.amount_paise)} on{" "}
                            {payment.billNo}. Confirm only after the merchant
                            app or soundbox, never from a guest screen.
                          </Text>
                          {payment.vpa ? (
                            <UpiQr
                              vpa={payment.vpa}
                              payeeName={payment.payee_name ?? "Amudhen"}
                              amountPaise={payment.amount_paise}
                              billNo={payment.billNo}
                              label={payment.channel_label ?? "UPI"}
                            />
                          ) : null}
                          <TextInput
                            autoComplete="off"
                            label={`Amount seen for ${payment.channel_label ?? "UPI"}`}
                            value={seenAmount[payment.id] ?? ""}
                            onChange={(value) =>
                              setSeenAmount((current) => ({
                                ...current,
                                [payment.id]: value,
                              }))
                            }
                          />
                          <TextInput
                            autoComplete="off"
                            label={`UTR last 4 for ${payment.channel_label ?? "UPI"}`}
                            value={confirmUtr[payment.id] ?? ""}
                            onChange={(value) =>
                              setConfirmUtr((current) => ({
                                ...current,
                                [payment.id]: value,
                              }))
                            }
                            isOptional
                          />
                          {confirmUtr[payment.id] ? null : (
                            <Selector
                              label={`Why no UTR for ${payment.channel_label ?? "UPI"}?`}
                              options={noUtrReasons
                                .filter(
                                  (reason) => reason.value !== NO_UTR_OTHER,
                                )
                                .map((reason) => ({
                                  value: reason.value,
                                  label: reason.label,
                                }))}
                              value={
                                confirmReason[payment.id] ??
                                DEFAULT_NO_UTR_REASON
                              }
                              onChange={(value) =>
                                setConfirmReason((current) => ({
                                  ...current,
                                  [payment.id]: value ?? DEFAULT_NO_UTR_REASON,
                                }))
                              }
                            />
                          )}
                          <Button
                            label={`Confirm ${payment.channel_label ?? "UPI"}`}
                            isDisabled={busy || isOffline}
                            onClick={() => void confirmPending(payment)}
                          />
                        </VStack>
                      ))}
                  </VStack>
                ) : payments.length === 2 || payments[0]?.method === "cash" ? (
                  keypadBlock
                ) : (
                  <VStack gap={0} className="pos-keypad-area" />
                )}

                <VStack gap={1} className="pos-pay-result" aria-live="polite">
                  {changePaise !== null && changePaise > 0 ? (
                    <HStack
                      hAlign="between"
                      width="100%"
                      className="pos-row pos-result-change"
                    >
                      <Text>Balance to return</Text>
                      <Text hasTabularNumbers>{formatPaise(changePaise)}</Text>
                    </HStack>
                  ) : shortPaise !== null && shortPaise > 0 ? (
                    <HStack
                      hAlign="between"
                      width="100%"
                      className="pos-row pos-result-short"
                    >
                      <Text>Short by</Text>
                      <Text hasTabularNumbers>{formatPaise(shortPaise)}</Text>
                    </HStack>
                  ) : null}
                </VStack>
              </VStack>
            </Grid>

            <HStack
              gap={3}
              vAlign="center"
              hAlign="between"
              className="pos-checkout-footer pos-checkout-actions"
            >
              <Button
                label="Back"
                variant="secondary"
                size="lg"
                data-checkout-back
                onClick={closeCheckout}
              />
              <HStack gap={3} vAlign="center" className="pos-checkout-complete">
                {blockReason && !busy ? (
                  <Text className="pos-block-reason" aria-live="polite">
                    {blockReason}
                  </Text>
                ) : null}
                {settlingBill && !needsPrint && !openBill ? (
                  <Button
                    label="Print again"
                    variant="secondary"
                    size="lg"
                    data-checkout-back
                    isDisabled={
                      busy || isOffline || settlingBill.print === "checking"
                    }
                    onClick={() => void printAgain()}
                  />
                ) : null}
                {settlingBill &&
                !openBill &&
                settlingBill.bills.length === 1 &&
                settlingBill.print !== "checking" ? (
                  <Button
                    label={
                      (settlingBill.bills[0]?.revisionNo ?? 1) > 1
                        ? `Edit items · Rev ${settlingBill.bills[0]?.revisionNo}`
                        : "Edit items"
                    }
                    variant="secondary"
                    size="lg"
                    data-checkout-back
                    isDisabled={busy || isOffline}
                    onClick={() => void startEdit()}
                  />
                ) : null}
                <Button
                  label={
                    needsPrint && !openBill
                      ? "Print bill (Enter)"
                      : "Complete payment (Enter)"
                  }
                  size="lg"
                  className="pos-continue pos-complete"
                  isLoading={busy}
                  isDisabled={blockReason !== null}
                  onClick={() => void takePayment()}
                />
              </HStack>
            </HStack>
          </VStack>
        ) : null}
      </Dialog>

      <AppDialog
        isOpen={floorOpen}
        onOpenChange={setFloorOpen}
        width={720}
        title="Floor"
        titleEnd={
          <Button
            label="Manage in Tables"
            as={Link}
            href="/tables"
            variant="secondary"
            size="sm"
            onClick={(event) => {
              event.currentTarget.closest("dialog")?.close();
              setFloorOpen(false);
            }}
          />
        }
      >
        <VStack gap={2}>
          {/* Mounted only while open: the map refetches the floor and
              polls it, which the POS does not need in the background. */}
          {floorOpen ? (
            <FloorMap
              rooms={rooms}
              tables={tables}
              variants={floorVariants}
              role={role}
              onSettleBill={(bill) => {
                setFloorOpen(false);
                beginSettlement(bill);
              }}
              onOpenBill={(bill) => {
                setFloorOpen(false);
                void viewOpenBill(bill);
              }}
            />
          ) : null}
        </VStack>
      </AppDialog>

      <UnpaidBills
        isOpen={unpaidOpen}
        onOpenChange={setUnpaidOpen}
        onOpenBill={(bill) => {
          setUnpaidOpen(false);
          void viewOpenBill(bill);
        }}
      />

      {receipts.length > 0
        ? createPortal(
            <VStack className="pos-print-root" gap={2}>
              {receipts.map((bill) => (
                <PrintBill
                  key={bill.billId}
                  receipt={bill}
                  cashTender={receipts.length === 1 ? tillCash : null}
                  isProvisional={!receiptOpen}
                  isPrinting
                />
              ))}
            </VStack>,
            document.body,
          )
        : null}
      {receipts[0] && receiptOpen ? (
        <AppDialog
          isOpen={receiptOpen}
          onOpenChange={(open) => {
            if (!open) {
              startNewOrder();
            }
          }}
          width={420}
          title="Order complete"
          footer={
            <>
              {whatsappOn ? <SendBillLink billId={receipts[0].billId} /> : null}
              <Button
                label={isReprinting ? "Printing…" : "Reprint (R)"}
                variant="secondary"
                size="lg"
                isDisabled={isReprinting}
                isLoading={isReprinting}
                onClick={() => {
                  void reprintBill();
                }}
              />
              <Button
                label="New order (Enter)"
                size="lg"
                className="pos-continue"
                isDisabled={isReprinting}
                onClick={startNewOrder}
              />
            </>
          }
        >
          <VStack gap={3} className="pos-done">
            <Text>
              {receipts.length === 1
                ? `Bill ${receipts[0].billNo} is paid.`
                : `Bills ${receipts.map((bill) => bill.billNo).join(", ")} are paid.`}
            </Text>
            {printProblem ? (
              <Banner
                status="warning"
                title="This bill was not printed."
                description="Press Reprint (R) to print it now."
                collapsible={false}
              />
            ) : null}
            {reprintError ? (
              <Banner status="error" title={reprintError} collapsible={false} />
            ) : null}
            <HStack hAlign="between" width="100%" className="pos-row">
              <Text>Total</Text>
              <Text weight="bold" hasTabularNumbers>
                {formatPaise(paidTotalPaise ?? receipts[0].totalPaise)}
              </Text>
            </HStack>
            {(receipts.length === 1 ? receipts[0].payments : []).map(
              (payment, index) => (
                <HStack
                  key={`${payment.method}-${index}`}
                  hAlign="between"
                  width="100%"
                  className="pos-row"
                >
                  <Text type="supporting">
                    {methodLabel[payment.method as PaymentMethod] ??
                      payment.method}
                  </Text>
                  <Text type="supporting" hasTabularNumbers>
                    {formatPaise(payment.amountPaise)}
                  </Text>
                </HStack>
              ),
            )}
            {tillCash && tillCash.changePaise > 0 ? (
              <HStack
                hAlign="between"
                width="100%"
                className="pos-row pos-total"
              >
                <Text weight="bold">Change to return</Text>
                <Text weight="bold" size="lg" hasTabularNumbers>
                  {formatPaise(tillCash.changePaise)}
                </Text>
              </HStack>
            ) : null}
          </VStack>
        </AppDialog>
      ) : null}
    </VStack>
  );
}
