"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { Theme } from "@astryxdesign/core/theme";
import { useRouter } from "next/navigation";
import {
  useEffect,
  useState,
  useSyncExternalStore,
  useTransition,
} from "react";

import { SectionCard } from "@/components/staff/section-card";
import { DishPhoto } from "@/components/staff/dish-photo";
import { RequestBill } from "@/app/(customer)/t/[token]/request-bill";
import { useColorMode } from "@/app/providers";
import {
  customerFeedback,
  customerOrderStatus,
  customerServiceRequest,
  placeCustomerOrder,
} from "@/lib/customer/actions";
import {
  customerCartSchema,
  customerOrderRefSchema,
  PRICES_CHANGED_MESSAGE,
  type CustomerCartLine,
  type CustomerMenu,
  type CustomerOrder,
} from "@/lib/customer/schema";
import { formatPaise } from "@/lib/money/format";
import { brandFromSettings, themeForRestaurant } from "@/themes/restaurant";
import { ShopLogo } from "@/components/staff/shop-logo";
import { logoUrl } from "@/lib/restaurant/logo";
import { itemLabel, variantLabel } from "@/lib/menu/variant-label";

const emptyCart: CustomerCartLine[] = [];
const storedListeners = new Set<() => void>();
const cartCaches = new Map<
  string,
  { raw: string; value: CustomerCartLine[] }
>();

function subscribeStored(onChange: () => void) {
  storedListeners.add(onChange);
  return () => {
    storedListeners.delete(onChange);
  };
}

function notifyStored() {
  for (const listener of storedListeners) {
    listener();
  }
}

function readCart(token: string): CustomerCartLine[] {
  if (typeof window === "undefined") {
    return emptyCart;
  }
  const raw = sessionStorage.getItem(cartKey(token)) ?? "";
  const cached = cartCaches.get(token);
  if (cached?.raw === raw) {
    return cached.value;
  }
  let value = emptyCart;
  if (raw) {
    try {
      const parsed = customerCartSchema.safeParse(JSON.parse(raw));
      if (parsed.success) {
        value = parsed.data;
      }
    } catch {
      value = emptyCart;
    }
  }
  cartCaches.set(token, { raw, value });
  return value;
}

function writeCart(token: string, value: CustomerCartLine[]) {
  const raw = JSON.stringify(value);
  sessionStorage.setItem(cartKey(token), raw);
  cartCaches.set(token, { raw, value });
  notifyStored();
}

function readOrderRef(token: string): string | null {
  if (typeof window === "undefined") {
    return null;
  }
  const stored = sessionStorage.getItem(orderKey(token));
  if (stored && customerOrderRefSchema.safeParse(stored).success) {
    return stored;
  }
  return null;
}

function writeOrderRef(token: string, next: string) {
  sessionStorage.setItem(orderKey(token), next);
  notifyStored();
}

const stateCopy: Record<CustomerOrder["state"], string> = {
  waiting: "Waiting for the restaurant to accept this order.",
  received: "Received. The kitchen has the order.",
  new: "Received by the kitchen.",
  preparing: "Being prepared.",
  ready: "Ready.",
  served: "Served.",
  settled: "Paid.",
};

function cartKey(token: string) {
  return `customer-cart:${token}`;
}

function orderKey(token: string) {
  return `customer-order:${token}`;
}

function sameLine(left: CustomerCartLine, right: CustomerCartLine) {
  return (
    left.variantId === right.variantId &&
    left.addonIds.join() === right.addonIds.join()
  );
}

function brandFor(menu: CustomerMenu) {
  return themeForRestaurant(
    brandFromSettings({ primary: menu.primary, accent: null }, menu.logo),
  );
}

export function CustomerTable({
  token,
  menu,
}: {
  token: string;
  menu: CustomerMenu;
}) {
  const { mode } = useColorMode();
  return (
    <Theme theme={brandFor(menu)} mode={mode}>
      <TableExperience token={token} menu={menu} />
    </Theme>
  );
}

function TableExperience({
  token,
  menu,
}: {
  token: string;
  menu: CustomerMenu;
}) {
  const router = useRouter();
  const cart = useSyncExternalStore(
    subscribeStored,
    () => readCart(token),
    () => emptyCart,
  );
  const orderRef = useSyncExternalStore(
    subscribeStored,
    () => readOrderRef(token),
    () => null,
  );
  const [order, setOrder] = useState<CustomerOrder | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const [callMessage, setCallMessage] = useState<string | null>(null);
  const [payMessage, setPayMessage] = useState<string | null>(null);
  const [rating, setRating] = useState("5");
  const [comment, setComment] = useState("");
  const [isPlacing, startPlace] = useTransition();
  const [isCalling, startCall] = useTransition();
  const [isPaying, startPay] = useTransition();
  const [isRating, startRating] = useTransition();

  function setCart(
    update:
      | CustomerCartLine[]
      | ((current: CustomerCartLine[]) => CustomerCartLine[]),
  ) {
    const current = readCart(token);
    writeCart(token, typeof update === "function" ? update(current) : update);
  }

  function setOrderRef(next: string) {
    writeOrderRef(token, next);
  }

  useEffect(() => {
    if (!orderRef) {
      return;
    }
    let stopped = false;
    const load = () => {
      void customerOrderStatus(token, orderRef).then((result) => {
        if (!stopped) {
          setOrder(result.order);
        }
      });
    };
    load();
    const timer = setInterval(load, 5000);
    return () => {
      stopped = true;
      clearInterval(timer);
    };
  }, [orderRef, token]);

  const [query, setQuery] = useState("");
  const [category, setCategory] = useState("All");
  const needle = query.trim().toLowerCase();
  const categoryNames = [
    "All",
    ...new Set(menu.items.map((item) => item.categoryName ?? "Menu")),
  ];
  const visibleItems = menu.items.filter((item) => {
    const group = item.categoryName ?? "Menu";
    if (category !== "All" && group !== category) {
      return false;
    }
    return needle === "" || item.name.toLowerCase().includes(needle);
  });
  const categories = new Map<string, CustomerMenu["items"]>();
  for (const item of visibleItems) {
    const name = item.categoryName ?? "Menu";
    const group = categories.get(name) ?? [];
    group.push(item);
    categories.set(name, group);
  }
  /** The price of one, with add-ons, as this page shows it. */
  function unitPaise(line: CustomerCartLine): number | undefined {
    for (const item of menu.items) {
      const variant = item.variants.find(
        (entry) => entry.id === line.variantId,
      );
      if (variant) {
        return item.addons
          .filter((addon) => line.addonIds.includes(addon.id))
          .reduce((sum, addon) => sum + addon.pricePaise, variant.pricePaise);
      }
    }
    return undefined;
  }
  const cartPaise = cart.reduce(
    (sum, line) => sum + (unitPaise(line) ?? 0) * line.qty,
    0,
  );

  return (
    <VStack gap={4} padding={4}>
      <HStack gap={3} vAlign="center">
        <ShopLogo
          name={menu.restaurantName}
          logo={logoUrl(menu.logo)}
          size={48}
        />
        <VStack gap={0}>
          <Text weight="semibold">{menu.restaurantName}</Text>
          <Heading level={1}>
            Table {menu.tableName} — AC
            {menu.floorName ? ` · ${menu.floorName}` : ""}
          </Heading>
          <Text type="supporting">Scan to view menu & order</Text>
        </VStack>
      </HStack>
      <TextInput
        label="Search menu"
        value={query}
        onChange={setQuery}
        placeholder="Search dishes"
      />
      <HStack gap={2} wrap="wrap">
        {categoryNames.map((name) => (
          <Button
            key={name}
            label={name}
            size="sm"
            variant={name === category ? "primary" : "secondary"}
            onClick={() => setCategory(name)}
          />
        ))}
      </HStack>
      {menu.items.length === 0 ? (
        <Text>The menu is empty. Please ask staff.</Text>
      ) : visibleItems.length === 0 ? (
        <Text>No dishes match that search.</Text>
      ) : null}
      {menu.needsApproval ? (
        <Text>
          The restaurant confirms the order before the kitchen starts it.
        </Text>
      ) : null}
      {message ? (
        <Banner status="error" title={message} collapsible={false} />
      ) : null}

      {[...categories.entries()].map(([category, items]) => (
        <VStack key={category} gap={3}>
          <Heading level={2}>{category}</Heading>
          {items.map((item) => (
            <MenuItem
              key={item.id}
              item={item}
              onAdd={(line) => {
                setMessage(null);
                setCart((current) => {
                  const match = current.find((existing) =>
                    sameLine(existing, line),
                  );
                  if (match) {
                    return current.map((existing) =>
                      sameLine(existing, line)
                        ? {
                            ...existing,
                            qty: Math.min(20, existing.qty + line.qty),
                          }
                        : existing,
                    );
                  }
                  if (current.length >= 20) {
                    return current;
                  }
                  return [...current, line];
                });
              }}
            />
          ))}
        </VStack>
      ))}

      <SectionCard title="Your cart">
        {cart.length === 0 ? <Text>Your cart is empty.</Text> : null}
        {cart.map((line) => {
          const named = describeLine(menu, line);
          return (
            <HStack key={`${line.variantId}:${line.addonIds.join()}`} gap={2}>
              <Text>
                {named} × {line.qty}
              </Text>
              <Button
                label={`Increase ${named}`}
                variant="secondary"
                size="sm"
                onClick={() =>
                  setCart((current) =>
                    current.map((existing) =>
                      sameLine(existing, line)
                        ? { ...existing, qty: Math.min(20, existing.qty + 1) }
                        : existing,
                    ),
                  )
                }
              />
              <Button
                label={`Decrease ${named}`}
                variant="secondary"
                size="sm"
                onClick={() =>
                  setCart((current) =>
                    current.flatMap((existing) => {
                      if (!sameLine(existing, line)) {
                        return [existing];
                      }
                      if (existing.qty <= 1) {
                        return [];
                      }
                      return [{ ...existing, qty: existing.qty - 1 }];
                    }),
                  )
                }
              />
            </HStack>
          );
        })}
        {cart.length > 0 ? (
          <VStack gap={1}>
            <Text weight="semibold">
              Estimated total {formatPaise(cartPaise)}
            </Text>
            <Text type="supporting">Taxes as per bill at counter</Text>
          </VStack>
        ) : null}
        <Button
          label={`Place order for Table ${menu.tableName}`}
          isDisabled={isPlacing || cart.length === 0}
          onClick={() => {
            setMessage(null);
            startPlace(async () => {
              const result = await placeCustomerOrder(
                token,
                cart.map((line) => ({
                  ...line,
                  seenUnitPaise: unitPaise(line),
                })),
              );
              if (result.error === PRICES_CHANGED_MESSAGE) {
                // Show the new prices; the guest decides again.
                router.refresh();
              }
              if (result.error || !result.order) {
                setMessage(result.error ?? "The order could not be placed.");
                return;
              }
              setOrder(result.order);
              setOrderRef(result.order.orderRef);
              setCart([]);
            });
          }}
        />
      </SectionCard>

      {order ? (
        <SectionCard title="Your order">
          <Text weight="semibold">
            Your order is placed — please pay at the counter
          </Text>
          {order.billNo ? <Text>Order {order.billNo}</Text> : null}
          <Text>
            Table {menu.tableName}. {stateCopy[order.state]}
          </Text>
          {order.lines.map((line) => (
            <Text key={`${line.name}:${line.variant}:${line.qty}`}>
              {line.name}
              {variantLabel(line.variant)
                ? ` ${variantLabel(line.variant)}`
                : ""}{" "}
              × {line.qty}. {formatPaise(line.lineTotalPaise)}
            </Text>
          ))}
          <Text>Total {formatPaise(order.totalPaise)}</Text>
          {order.canRate ? (
            <VStack gap={2}>
              <Text>How was the meal?</Text>
              <HStack gap={2}>
                {["1", "2", "3", "4", "5"].map((score) => (
                  <Button
                    key={score}
                    label={
                      score === rating
                        ? `${score} star selected`
                        : `${score} star`
                    }
                    variant={score === rating ? "primary" : "secondary"}
                    size="sm"
                    onClick={() => setRating(score)}
                  />
                ))}
              </HStack>
              <TextInput
                label="Comment"
                value={comment}
                onChange={setComment}
                description="Optional note for the restaurant."
              />
              <Button
                label="Send rating"
                isDisabled={isRating}
                onClick={() => {
                  if (!orderRef) {
                    return;
                  }
                  startRating(async () => {
                    const result = await customerFeedback({
                      token,
                      orderRef,
                      rating: Number(rating),
                      comment,
                    });
                    if (result.error) {
                      setMessage(result.error);
                      return;
                    }
                    setOrder({ ...order, canRate: false, rated: true });
                  });
                }}
              />
            </VStack>
          ) : null}
          {order.rated ? <Text>Thanks for the rating.</Text> : null}
        </SectionCard>
      ) : null}

      <SectionCard title="Ask the restaurant">
        {callMessage ? (
          <Banner
            status={
              callMessage === "Staff have been called." ? "success" : "error"
            }
            title={callMessage}
            collapsible={false}
          />
        ) : null}
        <Button
          label="Call staff"
          isDisabled={isCalling}
          onClick={() => {
            setCallMessage(null);
            startCall(async () => {
              const result = await customerServiceRequest(token, "call_staff");
              setCallMessage(result.error ?? "Staff have been called.");
            });
          }}
        />
        <RequestBill token={token} />
        {payMessage ? (
          <Banner
            status={
              payMessage.startsWith("The counter has been told")
                ? "info"
                : "error"
            }
            title={payMessage}
            collapsible={false}
          />
        ) : null}
        <Button
          label="Pay at the counter"
          variant="secondary"
          isDisabled={isPaying}
          onClick={() => {
            setPayMessage(null);
            startPay(async () => {
              const result = await customerServiceRequest(
                token,
                "request_bill",
              );
              setPayMessage(
                result.error ??
                  "The counter has been told. Pay there when you are ready.",
              );
            });
          }}
        />
      </SectionCard>
    </VStack>
  );
}

function dietMark(diet: string) {
  if (diet === "veg") {
    return "Veg";
  }
  if (diet === "non_veg" || diet === "non-veg") {
    return "Non-veg";
  }
  return diet;
}

function describeLine(menu: CustomerMenu, line: CustomerCartLine) {
  for (const item of menu.items) {
    const variant = item.variants.find((entry) => entry.id === line.variantId);
    if (!variant) {
      continue;
    }
    const addons = item.addons
      .filter((addon) => line.addonIds.includes(addon.id))
      .map((addon) => addon.name);
    const extra = addons.length > 0 ? ` with ${addons.join(", ")}` : "";
    return `${itemLabel(item.name, variant.name).replace(", ", " ")}${extra}`;
  }
  return "Item";
}

function MenuItem({
  item,
  onAdd,
}: {
  item: CustomerMenu["items"][number];
  onAdd: (line: CustomerCartLine) => void;
}) {
  const [variantId, setVariantId] = useState(item.variants[0]?.id ?? "");
  const [addonIds, setAddonIds] = useState<string[]>([]);
  const [note, setNote] = useState<string | null>(null);
  const variant = item.variants.find((entry) => entry.id === variantId);
  const groups = new Map<string, typeof item.addons>();
  for (const addon of item.addons) {
    const group = groups.get(addon.groupName) ?? [];
    group.push(addon);
    groups.set(addon.groupName, group);
  }

  if (!variant) {
    return null;
  }

  return (
    <SectionCard title={item.name}>
      <HStack gap={2} vAlign="center">
        <DishPhoto src={item.imageUrl} />
        <Text>
          {dietMark(item.diet)}. {formatPaise(variant.pricePaise)}
          {item.available === false ? ". Not available" : ""}
        </Text>
      </HStack>
      {item.variants.length > 1 ? (
        <HStack gap={2}>
          {item.variants.map((entry) => (
            <Button
              key={entry.id}
              label={
                entry.id === variantId ? `${entry.name} selected` : entry.name
              }
              variant={entry.id === variantId ? "primary" : "secondary"}
              size="sm"
              onClick={() => setVariantId(entry.id)}
            />
          ))}
        </HStack>
      ) : null}
      {[...groups.entries()].map(([groupName, addons]) => (
        <VStack key={groupName} gap={2}>
          <Text>
            {groupName}. Choose {addons[0]?.minSelect ?? 0} to{" "}
            {addons[0]?.maxSelect ?? 0}.
          </Text>
          <HStack gap={2}>
            {addons.map((addon) => {
              const selected = addonIds.includes(addon.id);
              return (
                <Button
                  key={addon.id}
                  label={
                    selected
                      ? `${addon.name} added, ${formatPaise(addon.pricePaise)}`
                      : `Add ${addon.name}, ${formatPaise(addon.pricePaise)}`
                  }
                  variant={selected ? "primary" : "secondary"}
                  size="sm"
                  onClick={() => {
                    setAddonIds((current) => {
                      if (current.includes(addon.id)) {
                        return current.filter((id) => id !== addon.id);
                      }
                      const inGroup = addons.filter((entry) =>
                        current.includes(entry.id),
                      );
                      if (inGroup.length >= addon.maxSelect) {
                        if (addon.maxSelect === 1) {
                          const without = current.filter(
                            (id) => !addons.some((entry) => entry.id === id),
                          );
                          return [...without, addon.id];
                        }
                        return current;
                      }
                      return [...current, addon.id];
                    });
                  }}
                />
              );
            })}
          </HStack>
        </VStack>
      ))}
      {note ? <Text>{note}</Text> : null}
      <Button
        label={
          item.available === false
            ? `${item.name} is not available`
            : `Add ${item.name}`
        }
        isDisabled={item.available === false}
        onClick={() => {
          for (const addons of groups.values()) {
            const chosen = addons.filter((addon) =>
              addonIds.includes(addon.id),
            );
            const min = addons[0]?.minSelect ?? 0;
            if (chosen.length < min) {
              setNote(
                `Choose at least ${min} from ${addons[0]?.groupName ?? "the group"}.`,
              );
              return;
            }
          }
          setNote(null);
          onAdd({ variantId: variant.id, addonIds, qty: 1 });
        }}
      />
    </SectionCard>
  );
}
