"use client";

import { useEffect, useMemo, useState } from "react";

import { formatRupees } from "@/lib/money";
import { tablePlace } from "@/lib/place";
import { statusLabel, type PlacedOrder, type PublicItem, type PublicMenu } from "@/lib/types";

type DietFilter = "all" | "veg" | "non_veg";

type CartLine = {
  variantId: string;
  addonIds: string[];
  qty: number;
};

export function MenuScreen({
  menu: firstMenu,
  token,
}: {
  menu: PublicMenu;
  token: string;
}) {
  // Loaded again when the prices changed while the guest was choosing.
  const [menu, setMenu] = useState(firstMenu);
  const [query, setQuery] = useState("");
  const [diet, setDiet] = useState<DietFilter>("all");
  const [cart, setCart] = useState<Record<string, CartLine>>({});
  const [open, setOpen] = useState(false);
  const [placing, setPlacing] = useState(false);
  const [requestingBill, setRequestingBill] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [order, setOrder] = useState<PlacedOrder | null>(null);
  const [showBill, setShowBill] = useState(false);
  const [splash, setSplash] = useState(true);

  useEffect(() => {
    const reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    const timer = window.setTimeout(() => setSplash(false), reduced ? 400 : 1400);
    return () => window.clearTimeout(timer);
  }, []);

  useEffect(() => {
    const ref = sessionStorage.getItem(billKey(token));
    if (!ref) {
      return;
    }
    const url = `/api/public/orders?table=${encodeURIComponent(menu.tableName)}&token=${encodeURIComponent(token)}&ref=${encodeURIComponent(ref)}`;
    void fetch(url)
      .then((response) => (response.ok ? response.json() : null))
      .then((body: PlacedOrder | null) => {
        if (body?.orderRef) {
          setOrder(body);
        }
      })
      .catch(() => undefined);
  }, [menu.tableName, token]);

  const categories = useMemo(() => {
    const names: string[] = [];
    for (const item of menu.items) {
      if (!names.includes(item.category)) {
        names.push(item.category);
      }
    }
    return names;
  }, [menu.items]);

  const needle = query.trim().toLowerCase();
  const shown = menu.items.filter((item) => {
    if (diet === "veg" && item.diet !== "veg") {
      return false;
    }
    if (diet === "non_veg" && item.diet === "veg") {
      return false;
    }
    return needle === "" || item.name.toLowerCase().includes(needle);
  });
  const groups = categories
    .map((category) => ({
      category,
      items: shown.filter((item) => item.category === category),
    }))
    .filter((group) => group.items.length > 0);

  const lines = Object.values(cart).flatMap((line) => {
    const item = menu.items.find((entry) => entry.variantId === line.variantId);
    return item && line.qty > 0 ? [{ item, ...line }] : [];
  });
  const count = lines.reduce((sum, line) => sum + line.qty, 0);
  const subtotal = lines.reduce(
    (sum, line) => sum + linePrice(line.item, line.addonIds) * line.qty,
    0,
  );

  function setQty(variantId: string, addonIds: string[], next: number) {
    setCart((current) => {
      const copy = { ...current };
      if (next <= 0) {
        delete copy[variantId];
      } else {
        copy[variantId] = {
          variantId,
          addonIds,
          qty: Math.min(20, next),
        };
      }
      return copy;
    });
  }

  async function placeOrder(): Promise<PlacedOrder | null> {
    const response = await fetch("/api/public/orders", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        table: menu.tableName,
        token,
        lines: lines.map((line) => ({
          variantId: line.variantId,
          qty: line.qty,
          addonIds: line.addonIds,
          seenUnitPaise: linePrice(line.item, line.addonIds),
        })),
      }),
    });
    const body = (await response.json()) as PlacedOrder & {
      error?: string;
      pricesChanged?: boolean;
    };
    if (body.pricesChanged) {
      // Show the new prices first; the guest decides again.
      const fresh = await fetch(
        `/api/public/menu?table=${encodeURIComponent(menu.tableName)}&token=${encodeURIComponent(token)}`,
      );
      if (fresh.ok) {
        setMenu((await fresh.json()) as PublicMenu);
      }
    }
    if (!response.ok || body.error || !body.orderRef) {
      setError(body.error ?? "The order could not be placed. Please ask staff.");
      return null;
    }
    return body;
  }

  async function requestBill(): Promise<boolean> {
    const response = await fetch("/api/public/service-request", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        table: menu.tableName,
        token,
        kind: "request_bill",
      }),
    });
    const body = (await response.json()) as { ok?: boolean; error?: string };
    if (!response.ok || body.error) {
      setError(
        body.error ?? "The bill request could not be sent. Please ask staff.",
      );
      return false;
    }
    return true;
  }

  async function place() {
    setPlacing(true);
    setError(null);
    try {
      const body = await placeOrder();
      if (!body) {
        return;
      }
      sessionStorage.setItem(billKey(token), body.orderRef);
      setOrder(body);
      setShowBill(true);
      setCart({});
      setOpen(false);
    } catch {
      setError("The order could not be placed. Please ask staff.");
    } finally {
      setPlacing(false);
    }
  }

  async function placeAndRequestBill() {
    setPlacing(true);
    setRequestingBill(true);
    setError(null);
    try {
      // Place first; only then request the bill. Do not roll back on request failure.
      const orderBody = await placeOrder();
      if (!orderBody) {
        return;
      }
      sessionStorage.setItem(billKey(token), orderBody.orderRef);
      const requested = await requestBill();
      if (!requested) {
        setOrder(orderBody);
        setShowBill(true);
        setCart({});
        setOpen(false);
        setError(
          "Order placed, but the bill request did not go through — please ask staff",
        );
        return;
      }
      setOrder({ ...orderBody, billRequested: true });
      setShowBill(true);
      setCart({});
      setOpen(false);
    } catch {
      setError("The order could not be placed. Please ask staff.");
    } finally {
      setPlacing(false);
      setRequestingBill(false);
    }
  }

  const billOpen = order !== null && order.state !== "settled";
  const busy = placing || requestingBill;

  return (
    <main className="folio">
      {splash ? <Splash menu={menu} /> : null}
      <header className="letterhead">
        <p className="brand">{menu.restaurantName}</p>
        <h1 className="table-heading">
          {tablePlace(menu)}
        </h1>
        <p className="scan-line">Scan to view menu & order</p>
        <div className="tools">
          <label className="search">
            <SearchIcon />
            <span className="sr">Search</span>
            <input
              value={query}
              placeholder="Search dishes…"
              onChange={(event) => setQuery(event.target.value)}
            />
          </label>
          <div className="diet-toggle" role="group" aria-label="Veg filter">
            <Toggle label="All" pressed={diet === "all"} onClick={() => setDiet("all")} />
            <Toggle label="Veg" pressed={diet === "veg"} onClick={() => setDiet("veg")} />
            <Toggle
              label="Non-veg"
              pressed={diet === "non_veg"}
              onClick={() => setDiet("non_veg")}
            />
          </div>
        </div>
        <nav className="cats" aria-label="Categories">
          <button
            type="button"
            className="cat"
            aria-current={query === "" ? "true" : undefined}
            onClick={() => {
              setQuery("");
              window.scrollTo({ top: 0, behavior: "smooth" });
            }}
          >
            All
          </button>
          {categories.map((category) => (
            <button
              key={category}
              type="button"
              className="cat"
              onClick={() =>
                document.getElementById(sectionId(category))?.scrollIntoView({
                  behavior: "smooth",
                  block: "start",
                })
              }
            >
              {category}
            </button>
          ))}
        </nav>
      </header>

      {menu.items.length === 0 ? (
        <p className="empty">Menu is being updated — please ask staff.</p>
      ) : groups.length === 0 ? (
        <p className="empty">No dishes match…</p>
      ) : (
        groups.map((group) => (
          <section key={group.category} id={sectionId(group.category)} className="section">
            <h2 className="section-title">{group.category}</h2>
            {group.items.map((item) => (
              <DishRow
                key={item.variantId}
                item={item}
                line={cart[item.variantId]}
                onChange={setQty}
              />
            ))}
          </section>
        ))
      )}

      {count > 0 && !showBill ? (
        <div className="cart-bar">
          <p>
            {count} {count === 1 ? "item" : "items"} · {formatRupees(subtotal)}
          </p>
          <button type="button" onClick={() => setOpen(true)}>
            View Cart
          </button>
        </div>
      ) : null}

      {order && count === 0 && !showBill && !open ? (
        <div className="cart-bar">
          <p>
            Your bill
            {order.billNo ? ` ${order.billNo}` : ""} · {formatRupees(order.totalPaise)}
          </p>
          <div className="cart-bar-actions">
            {billOpen && order.state !== "settled" ? (
              <button
                type="button"
                className="secondary"
                disabled={requestingBill || order.billRequested === true}
                onClick={() => {
                  void (async () => {
                    setRequestingBill(true);
                    setError(null);
                    try {
                      const ok = await requestBill();
                      if (ok) {
                        setOrder({ ...order, billRequested: true });
                        setShowBill(true);
                      }
                    } catch {
                      setError(
                        "The bill request could not be sent. Please ask staff.",
                      );
                    } finally {
                      setRequestingBill(false);
                    }
                  })();
                }}
              >
                {order.billRequested
                  ? "Bill requested ✓"
                  : requestingBill
                    ? "Requesting…"
                    : "Request bill"}
              </button>
            ) : null}
            <button type="button" onClick={() => setShowBill(true)}>
              View bill
            </button>
          </div>
        </div>
      ) : null}

      {open && !showBill ? (
        <div className="sheet-back" onClick={() => setOpen(false)}>
          <div
            className="sheet"
            role="dialog"
            aria-label={`Cart for table ${menu.tableName}`}
            onClick={(event) => event.stopPropagation()}
          >
            <h2>Your order</h2>
            {lines.map((line) => (
              <div key={line.variantId} className="line">
                <p>
                  {line.item.name}
                  {addonNames(line.item, line.addonIds)}
                </p>
                <div className="stepper">
                  <button
                    type="button"
                    aria-label={`Decrease ${line.item.name}`}
                    onClick={() =>
                      setQty(line.variantId, line.addonIds, line.qty - 1)
                    }
                  >
                    −
                  </button>
                  <span>{line.qty}</span>
                  <button
                    type="button"
                    aria-label={`Increase ${line.item.name}`}
                    onClick={() =>
                      setQty(line.variantId, line.addonIds, line.qty + 1)
                    }
                  >
                    +
                  </button>
                </div>
                <p className="price">
                  {formatRupees(linePrice(line.item, line.addonIds) * line.qty)}
                </p>
              </div>
            ))}
            <div className="subtotal">
              <span>Estimated total</span>
              <span>{formatRupees(subtotal)}</span>
            </div>
            <p className="helper">
              {billOpen
                ? "This will be added to your bill."
                : "Taxes as per bill at counter"}
            </p>
            {error ? <p className="error">{error}</p> : null}
            <button
              type="button"
              className="place"
              disabled={busy || lines.length === 0}
              onClick={() => void place()}
            >
              {placing && !requestingBill
                ? "Placing…"
                : `Place Order · Table ${menu.tableName}`}
            </button>
            <button
              type="button"
              className="place secondary"
              disabled={busy || lines.length === 0}
              onClick={() => void placeAndRequestBill()}
            >
              {requestingBill
                ? "Placing & requesting…"
                : "Place order & Request bill"}
            </button>
          </div>
        </div>
      ) : null}

      {showBill && order ? (
        <div className="sheet-back" onClick={() => setShowBill(false)}>
          <div
            className="sheet"
            role="dialog"
            aria-label={`Bill for table ${menu.tableName}`}
            onClick={(event) => event.stopPropagation()}
          >
            {error ? <p className="error">{error}</p> : null}
            <Confirmation
              menu={menu}
              order={order}
              token={token}
              onUpdate={setOrder}
              onOrderMore={() => {
                setError(null);
                setShowBill(false);
              }}
              onRequestBill={async () => {
                setRequestingBill(true);
                setError(null);
                try {
                  const ok = await requestBill();
                  if (ok) {
                    setOrder({ ...order, billRequested: true });
                  }
                } catch {
                  setError(
                    "The bill request could not be sent. Please ask staff.",
                  );
                } finally {
                  setRequestingBill(false);
                }
              }}
              requestingBill={requestingBill}
            />
          </div>
        </div>
      ) : null}
    </main>
  );
}

function Splash({ menu }: { menu: PublicMenu }) {
  return (
    <div className="splash" role="status" aria-label={`${menu.restaurantName} menu`}>
      <div>
        <div className="splash-mark" />
        <p className="brand">{menu.restaurantName}</p>
        <h1>Table {menu.tableName}</h1>
        <p className="scan-line">Scan to view menu & order</p>
      </div>
    </div>
  );
}

function DishRow({
  item,
  line,
  onChange,
}: {
  item: PublicItem;
  line: CartLine | undefined;
  onChange: (variantId: string, addonIds: string[], qty: number) => void;
}) {
  const [addonIds, setAddonIds] = useState<string[]>(line?.addonIds ?? []);
  const [photoBroken, setPhotoBroken] = useState(false);
  const qty = line?.qty ?? 0;
  const groups = new Map<string, PublicItem["addons"]>();
  for (const addon of item.addons) {
    const list = groups.get(addon.groupName) ?? [];
    list.push(addon);
    groups.set(addon.groupName, list);
  }

  function choose(groupName: string, addonId: string, max: number) {
    const inGroup = item.addons
      .filter((addon) => addon.groupName === groupName)
      .map((addon) => addon.id);
    const outside = addonIds.filter((id) => !inGroup.includes(id));
    let next: string[];
    if (addonIds.includes(addonId)) {
      next = addonIds.filter((id) => id !== addonId);
    } else if (max <= 1) {
      next = [...outside, addonId];
    } else if (addonIds.filter((id) => inGroup.includes(id)).length < max) {
      next = [...addonIds, addonId];
    } else {
      next = [...outside, addonId];
    }
    setAddonIds(next);
    if (qty > 0) {
      onChange(item.variantId, next, qty);
    }
  }

  return (
    <article className={item.available ? "dish" : "dish is-off"}>
      {item.imageUrl && !photoBroken ? (
        // Photos are stored with the POS menu. A missing or broken one shows
        // the dish's first letter in the same space.
        // eslint-disable-next-line @next/next/no-img-element
        <img
          className="photo"
          src={item.imageUrl}
          alt={item.name}
          width={88}
          height={88}
          loading="lazy"
          decoding="async"
          onError={() => setPhotoBroken(true)}
        />
      ) : (
        <span className="photo photo-none" aria-hidden="true">
          {[...item.name.trim()][0]?.toUpperCase() ?? ""}
        </span>
      )}
      <div className="dish-copy">
        <div className="dish-line">
          <DietMark diet={item.diet} />
          <h3 className="dish-name">{item.name}</h3>
          <span className="leader" aria-hidden="true" />
          {item.available ? (
            <p className="price">{formatRupees(item.pricePaise)}</p>
          ) : null}
          {item.available ? (
            qty > 0 ? (
              <div className="stepper">
                <button
                  type="button"
                  aria-label={`Decrease ${item.name}`}
                  onClick={() => onChange(item.variantId, addonIds, qty - 1)}
                >
                  −
                </button>
                <span>{qty}</span>
                <button
                  type="button"
                  aria-label={`Increase ${item.name}`}
                  onClick={() => onChange(item.variantId, addonIds, qty + 1)}
                >
                  +
                </button>
              </div>
            ) : (
              <button
                type="button"
                className="add"
                onClick={() => onChange(item.variantId, addonIds, 1)}
              >
                Add
              </button>
            )
          ) : null}
        </div>
        {item.available ? null : <p className="unavailable">Not available</p>}
        {[...groups.entries()].map(([groupName, addons]) => (
          <div key={groupName} className="addons">
            <p className="addon-label">
              {groupName} — choose up to {addons[0]?.maxSelect ?? 1}
            </p>
            {addons.map((addon) => (
              <button
                key={addon.id}
                type="button"
                className="addon"
                aria-pressed={addonIds.includes(addon.id)}
                disabled={!item.available}
                onClick={() =>
                  choose(groupName, addon.id, addon.maxSelect)
                }
              >
                <span className="dot" />
                <span className="name">{addon.name}</span>
                <span className="leader" aria-hidden="true" />
                <span className="price">{formatRupees(addon.pricePaise)}</span>
              </button>
            ))}
          </div>
        ))}
      </div>
    </article>
  );
}

function Confirmation({
  menu,
  order,
  token,
  onUpdate,
  onOrderMore,
  onRequestBill,
  requestingBill,
}: {
  menu: PublicMenu;
  order: PlacedOrder;
  token: string;
  onUpdate: (order: PlacedOrder) => void;
  onOrderMore: () => void;
  onRequestBill: () => Promise<void>;
  requestingBill: boolean;
}) {
  const [label, setLabel] = useState(statusLabel(order.state));
  const billRequested = order.billRequested === true;
  useEffect(() => {
    const timer = setInterval(() => {
      const url = `/api/public/orders?table=${encodeURIComponent(menu.tableName)}&token=${encodeURIComponent(token)}&ref=${order.orderRef}`;
      void fetch(url)
        .then((response) => (response.ok ? response.json() : null))
        .then((body: PlacedOrder | null) => {
          if (body?.orderRef) {
            onUpdate(body);
            setLabel(statusLabel(body.state));
          }
        })
        .catch(() => undefined);
    }, 8000);
    return () => clearInterval(timer);
  }, [menu.tableName, token, order.orderRef, onUpdate]);
  return (
    <section className="confirm">
      <div className="check" aria-hidden="true">
        ✓
      </div>
      <h2>{order.state === "settled" ? "Bill paid" : "Added to your bill"}</h2>
      {order.billNo ? <p className="table-line">Bill {order.billNo}</p> : null}
      <p className="table-line">Table {menu.tableName}</p>
      <p className="scan-line">{label}</p>
      <ul>
        {order.lines.map((line, index) => (
          <li key={`${line.name}-${index}`}>
            <span>
              {line.qty} {line.name}
            </span>
            <span>{formatRupees(line.lineTotalPaise)}</span>
          </li>
        ))}
      </ul>
      <div className="subtotal">
        <span>Bill total</span>
        <span>{formatRupees(order.totalPaise)}</span>
      </div>
      <p className="scan-line">
        {order.state === "settled"
          ? "This bill is paid."
          : billRequested
            ? "Bill requested — please pay at the counter"
            : "Pay at the counter when you are ready."}
      </p>
      {order.state !== "settled" ? (
        <button
          type="button"
          className="place"
          disabled={requestingBill || billRequested}
          onClick={() => void onRequestBill()}
        >
          {billRequested
            ? "Bill requested ✓"
            : requestingBill
              ? "Requesting…"
              : "Request bill"}
        </button>
      ) : null}
      <button type="button" className="place secondary" onClick={onOrderMore}>
        Order more
      </button>
    </section>
  );
}

function billKey(token: string) {
  return `qr-bill:${token}`;
}

function Toggle({
  label,
  pressed,
  onClick,
}: {
  label: string;
  pressed: boolean;
  onClick: () => void;
}) {
  return (
    <button type="button" className="quiet" aria-pressed={pressed} onClick={onClick}>
      {label}
    </button>
  );
}

function DietMark({ diet }: { diet: PublicItem["diet"] }) {
  const kind = diet === "non_veg" ? "nonveg" : diet === "egg" ? "egg" : "veg";
  const label = diet === "non_veg" ? "Non-veg" : diet === "egg" ? "Egg" : "Veg";
  return (
    <span className={`mark mark-${kind}`} role="img" aria-label={label}>
      <i />
    </span>
  );
}

function SearchIcon() {
  return (
    <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true">
      <circle cx="7" cy="7" r="4.25" fill="none" stroke="currentColor" strokeWidth="1" />
      <path d="M10.2 10.2 L13 13" stroke="currentColor" strokeWidth="1" />
    </svg>
  );
}

function linePrice(item: PublicItem, addonIds: string[]) {
  const extra = item.addons
    .filter((addon) => addonIds.includes(addon.id))
    .reduce((sum, addon) => sum + addon.pricePaise, 0);
  return item.pricePaise + extra;
}

function addonNames(item: PublicItem, addonIds: string[]) {
  const names = item.addons
    .filter((addon) => addonIds.includes(addon.id))
    .map((addon) => addon.name);
  return names.length > 0 ? ` · ${names.join(", ")}` : "";
}

function sectionId(category: string) {
  return `cat-${category.toLowerCase().replace(/[^a-z0-9]+/g, "-")}`;
}
