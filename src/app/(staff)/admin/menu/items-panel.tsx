"use client";

import { AlertDialog } from "@astryxdesign/core/AlertDialog";
import { Avatar } from "@astryxdesign/core/Avatar";
import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { CheckboxInput } from "@astryxdesign/core/CheckboxInput";
import { Collapsible } from "@astryxdesign/core/Collapsible";
import { Divider } from "@astryxdesign/core/Divider";
import { Drawer, DrawerHeader } from "@astryxdesign/core/Drawer";
import { FileInput } from "@astryxdesign/core/FileInput";
import { Icon } from "@astryxdesign/core/Icon";
import { Layout, LayoutContent, LayoutFooter } from "@astryxdesign/core/Layout";
import { Selector } from "@astryxdesign/core/Selector";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { StatusDot } from "@astryxdesign/core/StatusDot";
import { Switch } from "@astryxdesign/core/Switch";
import { Table, pixel } from "@astryxdesign/core/Table";
import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useRouter } from "next/navigation";
import { useEffect, useRef, useState, useTransition } from "react";

import { AppIcon } from "@/components/icons/app-icon";
import { PhotoPreview } from "@/app/(staff)/admin/menu/photo-preview";

import { MoneyInput } from "@/components/staff/money-input";
import { PercentInput } from "@/components/staff/percent-input";
import {
  formatPercent,
  formatRupeesInput,
  parsePercent,
  parseRupees,
} from "@/lib/forms/units";
import {
  checkGuestPhotos,
  deleteMenuItem,
  removeMenuImage,
  saveAddon,
  saveAddonGroup,
  saveDish,
  saveMenuItem,
  saveVariant,
  setOrderPrice,
  setRoomPricesFromBase,
  uploadMenuImage,
} from "@/lib/menu/actions";
import { PHOTO_SOURCE_MAX_BYTES, preparePhoto } from "@/lib/menu/photo";
import {
  changedPrice,
  defaultStationForCategory,
  menuImageUrl,
  readRoomPrices,
} from "@/lib/menu/items";
import { formatRupees } from "@/lib/money/format";
import type { Database } from "@/lib/db/database.types";
import { dietLabel } from "@/lib/menu/diet";

type Diet = Database["public"]["Enums"]["diet_kind"];

const gstRates = ["0", "5", "12", "18"] as const;

const dietDot: Record<Diet, "success" | "error" | "warning"> = {
  veg: "success",
  non_veg: "error",
  egg: "warning",
};

type AddonRow = {
  key: string;
  id: string | null;
  name: string;
  price: string;
};

type GroupRow = {
  key: string;
  id: string | null;
  name: string;
  min: string;
  max: string;
  addons: AddonRow[];
};

type DeliveryRow = {
  key: string;
  variantName: string;
  price: string;
};

export type MenuItemDraft = {
  id: string;
  name: string;
  stationId: string;
  categoryId: string | null;
  diet: Diet;
  hsnCode: string;
  taxRateBp: number;
  taxInclusive: boolean;
  sku: string;
  active: boolean;
  available: boolean;
  imagePath: string | null;
  variants: {
    id: string;
    name: string;
    pricePaise: number;
    deliveryPaise: number | null;
    /** What guests pay in a room, by room id; missing means `pricePaise`. */
    roomPaise: Record<string, number>;
  }[];
  groups: {
    id: string;
    name: string;
    minSelect: number;
    maxSelect: number;
    addons: { id: string; name: string; pricePaise: number }[];
  }[];
};

/** More rooms than this do not fit in the list; the form shows them all. */
const ROOM_COLUMNS = 4;

function blankAddon(): AddonRow {
  return { key: crypto.randomUUID(), id: null, name: "", price: "" };
}

function blankGroup(): GroupRow {
  return {
    key: crypto.randomUUID(),
    id: null,
    name: "",
    min: "0",
    max: "1",
    addons: [blankAddon()],
  };
}

export function ItemsPanel({
  drafts,
  stations,
  categories,
  rooms = [],
}: {
  drafts: MenuItemDraft[];
  stations: { id: string; name: string }[];
  categories: { id: string; name: string }[];
  /** Every room, AC first, named with its type. Each can have its prices. */
  rooms?: { id: string; name: string }[];
}) {
  const router = useRouter();
  const [selected, setSelected] = useState<string[]>([]);
  const [bulkCategory, setBulkCategory] = useState<string | null>(null);
  const [bulkPercent, setBulkPercent] = useState("");
  const [optimisticAvailable, setOptimisticAvailable] = useState<
    Record<string, boolean>
  >({});
  const [open, setOpen] = useState(false);
  const [editingId, setEditingId] = useState<string | null>(null);
  const [name, setName] = useState("");
  const [categoryId, setCategoryId] = useState<string | null>(null);
  const [price, setPrice] = useState("");
  const [diet, setDiet] = useState<Diet>("veg");
  const [gst, setGst] = useState("5");
  const [taxInclusive, setTaxInclusive] = useState(false);
  const [image, setImage] = useState<File | null>(null);
  const [imagePath, setImagePath] = useState("");
  const [advanced, setAdvanced] = useState(false);
  const [hsnCode, setHsnCode] = useState("");
  const [sku, setSku] = useState("");
  const [stationId, setStationId] = useState<string | null>(null);
  const [groups, setGroups] = useState<GroupRow[]>([]);
  const [deliveries, setDeliveries] = useState<DeliveryRow[]>([]);
  const [roomPrices, setRoomPrices] = useState<Record<string, string>>({});
  const [percentRoomId, setPercentRoomId] = useState<string | null>(
    rooms[0]?.id ?? null,
  );
  const [roomPercent, setRoomPercent] = useState("");
  const [isReplacing, setIsReplacing] = useState(false);
  const [active, setActive] = useState(true);
  const [available, setAvailable] = useState(true);
  const [message, setMessage] = useState<string | null>(null);
  const [drawerMessage, setDrawerMessage] = useState<string | null>(null);
  const [isPending, startTransition] = useTransition();
  const [onlyNoPhoto, setOnlyNoPhoto] = useState(false);
  const [filterCategory, setFilterCategory] = useState<string | null>(null);
  const [roomPricingOpen, setRoomPricingOpen] = useState(false);
  const [deleteTarget, setDeleteTarget] = useState<MenuItemDraft | null>(null);
  const [guestProblem, setGuestProblem] = useState<string | null>(null);
  const photoInput = useRef<HTMLInputElement>(null);
  const photoItem = useRef<MenuItemDraft | null>(null);

  const withoutPhoto = drafts.filter((item) => !item.imagePath);
  const shown = drafts.filter((item) => {
    if (onlyNoPhoto && item.imagePath) return false;
    if (filterCategory && item.categoryId !== filterCategory) return false;
    return true;
  });

  // After the page is shown: the guest menu is another site and may be slow.
  useEffect(() => {
    let isCurrent = true;
    checkGuestPhotos().then(
      (problem) => isCurrent && setGuestProblem(problem),
      () => undefined,
    );
    return () => {
      isCurrent = false;
    };
  }, []);

  /** Shrinks the photo, then uploads it to a saved item. */
  async function sendPhoto(itemId: string, file: File) {
    const prepared = await preparePhoto(file);
    if (prepared.error !== null) {
      return { error: prepared.error, path: undefined };
    }
    const body = new FormData();
    body.set("image", prepared.file);
    return uploadMenuImage(itemId, body);
  }

  function choosePhoto(item: MenuItemDraft) {
    photoItem.current = item;
    photoInput.current?.click();
  }

  function uploadFromRow(file: File | undefined) {
    const item = photoItem.current;
    if (!item || !file) {
      return;
    }
    startTransition(async () => {
      const uploaded = await sendPhoto(item.id, file);
      setMessage(uploaded.error ?? `Photo saved for ${item.name}.`);
      router.refresh();
    });
  }

  function removePhoto(itemId: string) {
    startTransition(async () => {
      const removed = await removeMenuImage(itemId);
      setDrawerMessage(removed.error ?? "Photo removed.");
      if (!removed.error) {
        setImagePath("");
        router.refresh();
      }
    });
  }

  const categoryName = new Map(categories.map((row) => [row.id, row.name]));

  function stationForCategory(nextCategory: string | null) {
    return defaultStationForCategory(nextCategory, drafts, stations);
  }

  function resetDrawer() {
    setEditingId(null);
    setName("");
    setCategoryId(null);
    setPrice("");
    setDiet("veg");
    setGst("5");
    setTaxInclusive(false);
    setImage(null);
    setImagePath("");
    setAdvanced(false);
    setHsnCode("");
    setSku("");
    setStationId(null);
    setGroups([]);
    setDeliveries([]);
    setRoomPrices({});
    setActive(true);
    setAvailable(true);
    setDrawerMessage(null);
  }

  function openNew() {
    resetDrawer();
    setOpen(true);
  }

  function openEdit(draft: MenuItemDraft) {
    const [primary] = draft.variants;
    const gstShort = formatPercent(draft.taxRateBp).replace(/\.00$/, "");
    setEditingId(draft.id);
    setName(draft.name);
    setCategoryId(draft.categoryId);
    setPrice(primary ? formatRupeesInput(primary.pricePaise) : "");
    setDiet(draft.diet);
    setGst(
      (gstRates as readonly string[]).includes(gstShort)
        ? gstShort
        : formatPercent(draft.taxRateBp),
    );
    setTaxInclusive(draft.taxInclusive);
    setImage(null);
    setImagePath(draft.imagePath ?? "");
    setAdvanced(Boolean(draft.hsnCode || draft.sku));
    setHsnCode(draft.hsnCode);
    setSku(draft.sku);
    setStationId(draft.stationId);
    setGroups(
      draft.groups.map((group) => ({
        key: group.id,
        id: group.id,
        name: group.name,
        min: String(group.minSelect),
        max: String(group.maxSelect),
        addons: group.addons.map((addon) => ({
          key: addon.id,
          id: addon.id,
          name: addon.name,
          price: formatRupeesInput(addon.pricePaise),
        })),
      })),
    );
    setDeliveries(
      primary && primary.deliveryPaise !== null
        ? [
            {
              key: primary.id,
              variantName: primary.name,
              price: formatRupeesInput(primary.deliveryPaise),
            },
          ]
        : [],
    );
    setRoomPrices(
      Object.fromEntries(
        Object.entries(primary?.roomPaise ?? {}).map(([roomId, paise]) => [
          roomId,
          formatRupeesInput(paise),
        ]),
      ),
    );
    setActive(draft.active);
    setAvailable(draft.available);
    setDrawerMessage(null);
    setOpen(true);
  }

  function toggleSelected(id: string, checked: boolean) {
    setSelected((current) =>
      checked ? [...current, id] : current.filter((item) => item !== id),
    );
  }

  async function saveAvailability(draft: MenuItemDraft, next: boolean) {
    setOptimisticAvailable((current) => ({ ...current, [draft.id]: next }));
    const result = await saveMenuItem({
      id: draft.id,
      name: draft.name,
      categoryId: draft.categoryId,
      stationId: draft.stationId,
      diet: draft.diet,
      hsnCode: draft.hsnCode,
      taxRateBp: draft.taxRateBp,
      taxInclusive: draft.taxInclusive,
      imagePath: draft.imagePath ?? "",
      active: draft.active,
      available: next,
      sku: draft.sku,
    });
    if (result.error) {
      setOptimisticAvailable((current) => ({
        ...current,
        [draft.id]: draft.available,
      }));
      setMessage(result.error);
      return;
    }
    setMessage(next ? `${draft.name} is available.` : `${draft.name} 86'd.`);
    router.refresh();
  }

  async function handleSave() {
    setDrawerMessage(null);
    const trimmedName = name.trim();
    if (!trimmedName) {
      setDrawerMessage("Item name is required.");
      return;
    }
    const pricePaise = parseRupees(price);
    if (pricePaise === null) {
      setDrawerMessage("Enter a price, such as 120.00.");
      return;
    }
    const taxRateBp = parsePercent(gst);
    if (taxRateBp === null) {
      setDrawerMessage("Choose a GST rate.");
      return;
    }
    const station = stationId ?? stationForCategory(categoryId);
    if (!station) {
      setDrawerMessage("Choose a station in Advanced.");
      return;
    }

    const typedRooms = readRoomPrices(rooms, roomPrices);
    if (typedRooms.error) {
      setDrawerMessage(typedRooms.error);
      return;
    }

    // The dish and its price in every room are saved together.
    const saved = await saveDish({
      id: editingId,
      name: trimmedName,
      categoryId,
      stationId: station,
      diet,
      hsnCode,
      taxRateBp,
      taxInclusive,
      imagePath,
      active,
      available,
      sku,
      pricePaise,
      roomPrices: typedRooms.prices,
    });
    if (saved.error !== null) {
      setDrawerMessage(saved.error);
      return;
    }
    const { itemId, variantId } = saved;
    setEditingId(itemId);

    if (image) {
      const uploaded = await sendPhoto(itemId, image);
      if (uploaded.error) {
        setDrawerMessage(uploaded.error);
        return;
      }
      if (uploaded.path) {
        setImagePath(uploaded.path);
      }
      setImage(null);
    }

    for (const group of groups) {
      const groupName = group.name.trim();
      if (!groupName) {
        continue;
      }
      const savedGroup = await saveAddonGroup({
        id: group.id,
        itemId,
        name: groupName,
        minSelect: Number(group.min || "0"),
        maxSelect: Number(group.max || "0"),
      });
      if (savedGroup.error || !savedGroup.id) {
        setDrawerMessage(savedGroup.error ?? "Add-on group was not saved.");
        return;
      }
      for (const addon of group.addons) {
        const addonName = addon.name.trim();
        if (!addonName) {
          continue;
        }
        const addonPrice = parseRupees(addon.price);
        if (addonPrice === null) {
          setDrawerMessage(`Enter a price for add-on ${addonName}.`);
          return;
        }
        const savedAddon = await saveAddon({
          id: addon.id,
          groupId: savedGroup.id,
          name: addonName,
          pricePaise: addonPrice,
        });
        if (savedAddon.error) {
          setDrawerMessage(savedAddon.error ?? "Add-on was not saved.");
          return;
        }
      }
    }

    for (const row of deliveries) {
      if (!row.price.trim()) {
        continue;
      }
      const deliveryPaise = parseRupees(row.price);
      if (deliveryPaise === null) {
        setDrawerMessage("Enter a delivery price, such as 140.00.");
        return;
      }
      const priced = await setOrderPrice({
        orderType: "delivery",
        variantId,
        addonId: null,
        pricePaise: deliveryPaise,
      });
      if (priced.error) {
        setDrawerMessage(priced.error);
        return;
      }
    }

    setMessage(`${trimmedName} saved.`);
    setOpen(false);
    router.refresh();
  }

  const percentRoom = rooms.find((room) => room.id === percentRoomId);
  // Prices somebody typed for this room, which the percentage would replace.
  const typedCount = drafts.filter(
    (draft) =>
      percentRoomId !== null &&
      draft.variants[0]?.roomPaise[percentRoomId] !== undefined,
  ).length;

  function applyRoomPercent() {
    setIsReplacing(false);
    if (!percentRoomId) {
      return;
    }
    startTransition(async () => {
      const result = await setRoomPricesFromBase({
        floorId: percentRoomId,
        percent: roomPercent,
      });
      if (result.error) {
        setMessage(result.error);
        return;
      }
      setMessage(
        `${percentRoom?.name ?? "Room"} prices set for ${result.count} ${
          result.count === 1 ? "item" : "items"
        }.`,
      );
      router.refresh();
    });
  }

  function confirmDelete(item: MenuItemDraft) {
    startTransition(async () => {
      const result = await deleteMenuItem(item.id);
      if (result.error) {
        setMessage(result.error);
        return;
      }
      setDeleteTarget(null);
      setSelected((current) => current.filter((id) => id !== item.id));
      setMessage(`${item.name} removed.`);
      router.refresh();
    });
  }

  return (
    <VStack gap={3}>
      <HStack
        gap={3}
        vAlign="center"
        hAlign="between"
        wrap="wrap"
        className="menu-toolbar"
      >
        <HStack gap={2} vAlign="center" wrap="wrap">
          <Button label="Add item" variant="primary" onClick={openNew} />
          <Selector
            label="Filter by category"
            isLabelHidden
            placeholder="All categories"
            hasClear
            options={categories.map((category) => ({
              value: category.id,
              label: category.name,
            }))}
            value={filterCategory}
            onChange={setFilterCategory}
          />
          <Text type="supporting">
            {shown.length} {shown.length === 1 ? "item" : "items"}
          </Text>
        </HStack>
        <HStack gap={3} vAlign="center" wrap="wrap">
          <CheckboxInput
            label={`No photo (${withoutPhoto.length} of ${drafts.length})`}
            value={onlyNoPhoto}
            onChange={setOnlyNoPhoto}
          />
          <CheckboxInput
            label="Select all"
            value={
              shown.length > 0 &&
              shown.every((item) => selected.includes(item.id))
            }
            onChange={(checked) =>
              setSelected(checked ? shown.map((item) => item.id) : [])
            }
          />
          {rooms.length > 0 ? (
            <Button
              label="Room pricing"
              variant="secondary"
              onClick={() => setRoomPricingOpen((current) => !current)}
            />
          ) : null}
        </HStack>
      </HStack>
      {roomPricingOpen && rooms.length > 0 ? (
        <HStack
          gap={3}
          vAlign="end"
          wrap="wrap"
          className="menu-toolbar menu-room-bar"
        >
          <Selector
            label="Set prices for a room"
            options={rooms.map((room) => ({
              value: room.id,
              label: room.name,
            }))}
            value={percentRoomId ?? undefined}
            onChange={(value) => setPercentRoomId(value)}
          />
          <PercentInput
            label="Price + %"
            value={roomPercent}
            onChange={setRoomPercent}
            description="10 adds 10%."
          />
          <Button
            label="Apply room prices"
            variant="secondary"
            isDisabled={isPending || !percentRoomId || !roomPercent.trim()}
            onClick={() =>
              typedCount > 0 ? setIsReplacing(true) : applyRoomPercent()
            }
          />
          <AlertDialog
            isOpen={isReplacing}
            onOpenChange={setIsReplacing}
            title={`Replace the prices in ${percentRoom?.name ?? "this room"}?`}
            description={`${typedCount} ${
              typedCount === 1 ? "item has its" : "items have their"
            } own price there. It will be replaced by Price + ${roomPercent.trim()}%.`}
            actionLabel="Replace prices"
            onAction={applyRoomPercent}
          />
        </HStack>
      ) : null}
      <AlertDialog
        isOpen={deleteTarget !== null}
        onOpenChange={(next) => {
          if (!next) setDeleteTarget(null);
        }}
        title={`Remove ${deleteTarget?.name ?? "item"}?`}
        description="This removes the item from your menu and the POS register."
        actionLabel="Remove"
        onAction={() => {
          if (deleteTarget) confirmDelete(deleteTarget);
        }}
      />
      <input
        ref={photoInput}
        type="file"
        hidden
        accept="image/jpeg,image/png,image/webp"
        onChange={(event) => {
          const file = event.target.files?.[0];
          event.target.value = "";
          uploadFromRow(file);
        }}
      />
      {guestProblem ? (
        <Banner
          status="warning"
          title="Guests cannot see dish photos"
          description={guestProblem}
          collapsible={false}
        />
      ) : null}
      {onlyNoPhoto && shown.length === 0 ? (
        <Text>Every item has a photo.</Text>
      ) : null}

      {selected.length > 0 ? (
        <HStack
          gap={3}
          vAlign="end"
          wrap="wrap"
          className="menu-toolbar menu-room-bar"
        >
          <Text weight="semibold" className="menu-selected-count">
            {selected.length} selected
          </Text>
          <Selector
            label="Change category"
            hasClear
            options={categories.map((category) => ({
              value: category.id,
              label: category.name,
            }))}
            value={bulkCategory}
            onChange={setBulkCategory}
          />
          <Button
            label="Apply category"
            variant="secondary"
            isDisabled={!bulkCategory || isPending}
            onClick={() =>
              startTransition(async () => {
                const chosen = drafts.filter((item) =>
                  selected.includes(item.id),
                );
                for (const item of chosen) {
                  const result = await saveMenuItem({
                    id: item.id,
                    name: item.name,
                    categoryId: bulkCategory,
                    stationId: item.stationId,
                    diet: item.diet,
                    hsnCode: item.hsnCode,
                    taxRateBp: item.taxRateBp,
                    taxInclusive: item.taxInclusive,
                    imagePath: item.imagePath ?? "",
                    active: item.active,
                    available: item.available,
                    sku: item.sku,
                  });
                  if (result.error) {
                    setMessage(result.error);
                    return;
                  }
                }
                setMessage("Category updated.");
                setSelected([]);
                router.refresh();
              })
            }
          />
          <Button
            label="Mark unavailable"
            variant="secondary"
            isDisabled={isPending}
            onClick={() =>
              startTransition(async () => {
                const chosen = drafts.filter((item) =>
                  selected.includes(item.id),
                );
                for (const item of chosen) {
                  const result = await saveMenuItem({
                    id: item.id,
                    name: item.name,
                    categoryId: item.categoryId,
                    stationId: item.stationId,
                    diet: item.diet,
                    hsnCode: item.hsnCode,
                    taxRateBp: item.taxRateBp,
                    taxInclusive: item.taxInclusive,
                    imagePath: item.imagePath ?? "",
                    active: item.active,
                    available: false,
                    sku: item.sku,
                  });
                  if (result.error) {
                    setMessage(result.error);
                    return;
                  }
                }
                setMessage("Selected items marked unavailable.");
                setSelected([]);
                router.refresh();
              })
            }
          />
          <PercentInput
            label="% price change"
            value={bulkPercent}
            onChange={setBulkPercent}
            description="10 raises by 10%. Use -10 to lower."
          />
          <Button
            label="Apply price change"
            variant="secondary"
            isDisabled={isPending}
            onClick={() =>
              startTransition(async () => {
                const chosen = drafts.filter((item) =>
                  selected.includes(item.id),
                );
                for (const item of chosen) {
                  for (const variant of item.variants) {
                    const next = changedPrice(variant.pricePaise, bulkPercent);
                    if (next === null) {
                      setMessage(
                        "Enter a price change percent, such as 10 or -10.",
                      );
                      return;
                    }
                    const result = await saveVariant({
                      id: variant.id,
                      itemId: item.id,
                      name: variant.name,
                      pricePaise: next,
                      sku: "",
                    });
                    if (result.error) {
                      setMessage(result.error);
                      return;
                    }
                  }
                }
                setMessage("Prices updated.");
                setSelected([]);
                router.refresh();
              })
            }
          />
          <Button
            label="Remove selected"
            variant="secondary"
            isDisabled={isPending}
            onClick={() =>
              startTransition(async () => {
                for (const itemId of selected) {
                  const result = await deleteMenuItem(itemId);
                  if (result.error) {
                    setMessage(result.error);
                    return;
                  }
                }
                setMessage(`${selected.length} items removed.`);
                setSelected([]);
                router.refresh();
              })
            }
          />
        </HStack>
      ) : null}

      {message ? <Text>{message}</Text> : null}

      <Table
        data={shown}
        idKey="id"
        hasHover
        columns={[
          {
            key: "id",
            header: "Select",
            width: pixel(76),
            renderCell: (row) => (
              <CheckboxInput
                label={`Select ${row.name}`}
                isLabelHidden
                value={selected.includes(row.id)}
                onChange={(checked) => toggleSelected(row.id, checked)}
              />
            ),
          },
          {
            key: "imagePath",
            header: "Photo",
            width: pixel(170),
            renderCell: (row) => (
              <HStack gap={2} vAlign="center">
                <Avatar
                  name={row.name}
                  src={menuImageUrl(row.imagePath)}
                  alt=""
                  size={36}
                  shape="rounded"
                  tooltip={false}
                />
                <Button
                  label={row.imagePath ? "Change" : "Add photo"}
                  aria-label={`${row.imagePath ? "Change" : "Add"} photo for ${row.name}`}
                  size="sm"
                  variant={row.imagePath ? "ghost" : "secondary"}
                  isDisabled={isPending}
                  onClick={() => choosePhoto(row)}
                />
              </HStack>
            ),
          },
          { key: "name", header: "Name" },
          {
            key: "categoryId",
            header: "Category",
            renderCell: (row) => categoryName.get(row.categoryId ?? "") ?? "—",
          },
          {
            key: "variants",
            header: "Price",
            renderCell: (row) =>
              row.variants[0] ? formatRupees(row.variants[0].pricePaise) : "—",
          },
          ...rooms.slice(0, ROOM_COLUMNS).map((room) => ({
            key: `room-${room.id}`,
            header: room.name,
            renderCell: (row: MenuItemDraft) => {
              const paise = row.variants[0]?.roomPaise[room.id];
              return paise === undefined ? (
                <Text type="supporting">As Price</Text>
              ) : (
                formatRupees(paise)
              );
            },
          })),
          {
            key: "diet",
            header: "Diet",
            renderCell: (row) => (
              <HStack gap={1} vAlign="center">
                <StatusDot
                  variant={dietDot[row.diet]}
                  label={dietLabel(row.diet)}
                />
                <Text>{dietLabel(row.diet)}</Text>
              </HStack>
            ),
          },
          {
            key: "available",
            header: "Available",
            renderCell: (row) => (
              <Switch
                label={`Available ${row.name}`}
                isLabelHidden
                size="sm"
                value={optimisticAvailable[row.id] ?? row.available}
                onChange={(checked) =>
                  startTransition(() => saveAvailability(row, checked))
                }
              />
            ),
          },
          {
            key: "active",
            header: "Actions",
            width: pixel(152),
            renderCell: (row) => (
              <HStack gap={1} vAlign="center">
                <Button
                  label="Edit"
                  variant="secondary"
                  size="sm"
                  onClick={() => openEdit(row)}
                />
                <Button
                  label={`Remove ${row.name}`}
                  tooltip={`Remove ${row.name}`}
                  isIconOnly
                  variant="secondary"
                  size="sm"
                  className="pos-remove"
                  icon={<AppIcon name="delete" />}
                  isDisabled={isPending}
                  onClick={() => setDeleteTarget(row)}
                />
              </HStack>
            ),
          },
        ]}
      />

      <Drawer
        isOpen={open}
        onOpenChange={setOpen}
        label={editingId ? "Edit item" : "Add item"}
        width={500}
        purpose="form"
        padding={6}
      >
        <Layout
          height="fill"
          header={
            <DrawerHeader
              title={editingId ? "Edit item" : "Add item"}
              onOpenChange={setOpen}
              hasDivider
            />
          }
          content={
            <LayoutContent>
              <VStack gap={3}>
                <TextInput
                  label="Item name"
                  value={name}
                  onChange={setName}
                  isRequired
                />
                <Selector
                  label="Category"
                  hasClear
                  options={categories.map((category) => ({
                    value: category.id,
                    label: category.name,
                  }))}
                  value={categoryId}
                  onChange={(value) => {
                    setCategoryId(value);
                    setStationId(stationForCategory(value));
                  }}
                />
                <MoneyInput
                  label="Price"
                  value={price}
                  onChange={setPrice}
                  description={
                    rooms.length > 0
                      ? "Takeaway, and any room without its own price."
                      : undefined
                  }
                />
                {rooms.map((room) => (
                  <MoneyInput
                    key={room.id}
                    label={`Price in ${room.name}`}
                    isOptional
                    value={roomPrices[room.id] ?? ""}
                    placeholder={
                      price.trim() ? `${price.trim()}, as Price` : "As Price"
                    }
                    onChange={(value) =>
                      setRoomPrices((current) => ({
                        ...current,
                        [room.id]: value,
                      }))
                    }
                  />
                ))}
                <Selector
                  label="Diet"
                  options={[
                    { value: "veg", label: "Veg" },
                    { value: "non_veg", label: "Non-veg" },
                    { value: "egg", label: "Egg" },
                  ]}
                  value={diet}
                  onChange={(value) => {
                    if (
                      value === "veg" ||
                      value === "non_veg" ||
                      value === "egg"
                    ) {
                      setDiet(value);
                    }
                  }}
                />
                <Selector
                  label="GST"
                  options={[
                    ...gstRates.map((rate) => ({
                      value: rate,
                      label: `${rate}%`,
                    })),
                    ...(gstRates.includes(gst as (typeof gstRates)[number])
                      ? []
                      : [{ value: gst, label: `${gst}%` }]),
                  ]}
                  value={gst}
                  onChange={(value) => value && setGst(value)}
                />
                <Switch
                  label="Tax inclusive"
                  value={taxInclusive}
                  onChange={setTaxInclusive}
                />
                <FileInput
                  label="Image"
                  mode="dropzone"
                  value={image}
                  onChange={(file) =>
                    setImage(file instanceof File ? file : null)
                  }
                  accept="image/jpeg,image/png,image/webp"
                  maxSize={PHOTO_SOURCE_MAX_BYTES}
                  description="A JPEG, PNG or WebP up to 20 MB. It is made smaller for phones before it is saved."
                />
                {image ? <PhotoPreview file={image} /> : null}
                {imagePath && !image ? (
                  <HStack gap={2} vAlign="center">
                    <Avatar
                      name={name || "Item"}
                      src={menuImageUrl(imagePath)}
                      alt=""
                      size={36}
                      shape="rounded"
                      tooltip={false}
                    />
                    <Text color="secondary" size="sm">
                      Current photo saved. Drop a new file to replace it.
                    </Text>
                    {editingId ? (
                      <Button
                        label="Remove photo"
                        size="sm"
                        variant="secondary"
                        isDisabled={isPending}
                        onClick={() => removePhoto(editingId)}
                      />
                    ) : null}
                  </HStack>
                ) : null}

                <Collapsible
                  trigger="Advanced"
                  isOpen={advanced}
                  onOpenChange={setAdvanced}
                >
                  <VStack gap={2}>
                    <TextInput
                      label="HSN code"
                      value={hsnCode}
                      onChange={setHsnCode}
                    />
                    <TextInput label="SKU" value={sku} onChange={setSku} />
                    <Selector
                      label="Station"
                      hasClear
                      options={stations.map((station) => ({
                        value: station.id,
                        label: station.name,
                      }))}
                      value={stationId}
                      onChange={setStationId}
                      description="Defaults from the category."
                    />
                    <Switch
                      label="Active"
                      value={active}
                      onChange={setActive}
                    />
                  </VStack>
                </Collapsible>

                <Divider />

                <VStack gap={2}>
                  <Text weight="bold">Add-on groups</Text>
                  {groups.map((group) => (
                    <VStack key={group.key} gap={2}>
                      <HStack gap={2} vAlign="end">
                        <TextInput
                          label="Group name"
                          value={group.name}
                          onChange={(value) =>
                            setGroups((current) =>
                              current.map((item) =>
                                item.key === group.key
                                  ? { ...item, name: value }
                                  : item,
                              ),
                            )
                          }
                        />
                        <Button
                          label={`Remove ${group.name || "group"}`}
                          tooltip={`Remove ${group.name || "group"}`}
                          variant="secondary"
                          size="sm"
                          isIconOnly
                          icon={<Icon icon="close" size="sm" aria-hidden />}
                          onClick={() =>
                            setGroups((current) =>
                              current.filter((item) => item.key !== group.key),
                            )
                          }
                        />
                      </HStack>
                      <HStack gap={2}>
                        <TextInput
                          label="Minimum select"
                          value={group.min}
                          inputMode="numeric"
                          onChange={(value) =>
                            setGroups((current) =>
                              current.map((item) =>
                                item.key === group.key
                                  ? { ...item, min: value }
                                  : item,
                              ),
                            )
                          }
                        />
                        <TextInput
                          label="Maximum select"
                          value={group.max}
                          inputMode="numeric"
                          onChange={(value) =>
                            setGroups((current) =>
                              current.map((item) =>
                                item.key === group.key
                                  ? { ...item, max: value }
                                  : item,
                              ),
                            )
                          }
                        />
                      </HStack>
                      {group.addons.map((addon) => (
                        <HStack key={addon.key} gap={2} vAlign="end">
                          <TextInput
                            label="Add-on name"
                            value={addon.name}
                            onChange={(value) =>
                              setGroups((current) =>
                                current.map((item) =>
                                  item.key === group.key
                                    ? {
                                        ...item,
                                        addons: item.addons.map((entry) =>
                                          entry.key === addon.key
                                            ? { ...entry, name: value }
                                            : entry,
                                        ),
                                      }
                                    : item,
                                ),
                              )
                            }
                          />
                          <MoneyInput
                            label="Add-on price"
                            value={addon.price}
                            onChange={(value) =>
                              setGroups((current) =>
                                current.map((item) =>
                                  item.key === group.key
                                    ? {
                                        ...item,
                                        addons: item.addons.map((entry) =>
                                          entry.key === addon.key
                                            ? { ...entry, price: value }
                                            : entry,
                                        ),
                                      }
                                    : item,
                                ),
                              )
                            }
                          />
                          <Button
                            label={`Remove ${addon.name || "add-on"}`}
                            tooltip={`Remove ${addon.name || "add-on"}`}
                            variant="secondary"
                            size="sm"
                            isIconOnly
                            icon={<Icon icon="close" size="sm" aria-hidden />}
                            onClick={() =>
                              setGroups((current) =>
                                current.map((item) =>
                                  item.key === group.key
                                    ? {
                                        ...item,
                                        addons: item.addons.filter(
                                          (entry) => entry.key !== addon.key,
                                        ),
                                      }
                                    : item,
                                ),
                              )
                            }
                          />
                        </HStack>
                      ))}
                      <Button
                        label="+ Add add-on"
                        variant="secondary"
                        onClick={() =>
                          setGroups((current) =>
                            current.map((item) =>
                              item.key === group.key
                                ? {
                                    ...item,
                                    addons: [...item.addons, blankAddon()],
                                  }
                                : item,
                            ),
                          )
                        }
                      />
                    </VStack>
                  ))}
                  <Button
                    label="+ Add group"
                    variant="secondary"
                    onClick={() =>
                      setGroups((current) => [...current, blankGroup()])
                    }
                  />
                </VStack>

                <Divider />

                <VStack gap={2}>
                  <Text weight="bold">Delivery price overrides</Text>
                  <Text color="secondary" size="sm">
                    Leave empty to use the base price for delivery.
                  </Text>
                  {deliveries.map((row) => (
                    <HStack key={row.key} gap={2} vAlign="end">
                      <MoneyInput
                        label="Delivery price"
                        value={row.price}
                        onChange={(value) =>
                          setDeliveries((current) =>
                            current.map((item) =>
                              item.key === row.key
                                ? { ...item, price: value }
                                : item,
                            ),
                          )
                        }
                      />
                      <Button
                        label="Remove delivery price"
                        tooltip="Remove delivery price"
                        variant="secondary"
                        size="sm"
                        isIconOnly
                        icon={<Icon icon="close" size="sm" aria-hidden />}
                        onClick={() =>
                          setDeliveries((current) =>
                            current.filter((item) => item.key !== row.key),
                          )
                        }
                      />
                    </HStack>
                  ))}
                  {deliveries.length === 0 ? (
                    <Button
                      label="+ Add delivery price"
                      variant="secondary"
                      onClick={() =>
                        setDeliveries([
                          {
                            key: crypto.randomUUID(),
                            variantName: "Regular",
                            price: "",
                          },
                        ])
                      }
                    />
                  ) : null}
                </VStack>
              </VStack>
            </LayoutContent>
          }
          footer={
            <LayoutFooter hasDivider>
              <HStack gap={2} hAlign="end" vAlign="center" width="100%">
                {drawerMessage ? <Text>{drawerMessage}</Text> : null}
                <Button
                  label="Save"
                  variant="primary"
                  isLoading={isPending}
                  onClick={() => startTransition(handleSave)}
                />
              </HStack>
            </LayoutFooter>
          }
        />
      </Drawer>
    </VStack>
  );
}
