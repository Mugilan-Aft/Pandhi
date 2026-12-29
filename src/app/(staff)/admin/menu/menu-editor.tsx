"use client";

import { SectionCard } from "@/components/staff/section-card";

import { Button } from "@astryxdesign/core/Button";
import { FileInput } from "@astryxdesign/core/FileInput";
import { Selector } from "@astryxdesign/core/Selector";
import { VStack } from "@astryxdesign/core/Stack";
import { Switch } from "@astryxdesign/core/Switch";
import { Table } from "@astryxdesign/core/Table";
import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useState, useTransition } from "react";

import { MoneyInput } from "@/components/staff/money-input";
import { PercentInput } from "@/components/staff/percent-input";
import { TimeInput } from "@/components/staff/time-input";
import {
  formatPercent,
  formatRupeesInput,
  formatTime,
  parsePercent,
  parseRupees,
  parseTime,
} from "@/lib/forms/units";

import {
  exportMenuCsv,
  importMenuCsv,
  previewMenuCsv,
  saveCategory,
  saveDiscount,
  saveStation,
} from "@/lib/menu/actions";

import {
  ItemsPanel,
  type MenuItemDraft,
} from "@/app/(staff)/admin/menu/items-panel";
import { ChoiceButtons } from "@/components/staff/choice-buttons";
import { saveText } from "@/lib/files/save-file";

export type { MenuItemDraft };

export type DiscountDraft = {
  id: string;
  name: string;
  kind: "percent" | "flat";
  percentBp: number | null;
  flatPaise: number | null;
  scope: "item" | "category" | "bill";
  menuItemId: string | null;
  categoryId: string | null;
  startMinute: number | null;
  endMinute: number | null;
  requiresManagerApproval: boolean;
  cashierMaxPaise: number | null;
};

export function MenuEditor({
  stations,
  categories,
  itemDrafts = [],
  discountDrafts = [],
  rooms = [],
}: {
  stations: { id: string; name: string }[];
  categories: { id: string; name: string }[];
  rules?: { id: string; name: string; kind: string; scope: string }[];
  itemDrafts?: MenuItemDraft[];
  discountDrafts?: DiscountDraft[];
  rooms?: { id: string; name: string }[];
}) {
  const [tab, setTab] = useState("items");

  return (
    <VStack gap={4}>
      <ChoiceButtons
        label="Menu sections"
        appearance="tabs"
        value={tab}
        onChange={setTab}
        options={[
          { value: "items", label: "Items" },
          { value: "categories", label: "Categories" },
          { value: "stations", label: "Stations" },
          { value: "discounts", label: "Discounts" },
          { value: "import", label: "Import" },
        ]}
      />
      {tab === "items" ? (
        <ItemsPanel
          drafts={itemDrafts}
          stations={stations}
          categories={categories}
          rooms={rooms}
        />
      ) : null}
      {tab === "categories" ? (
        <NamePanel
          label="Category"
          names={categories.map((row) => row.name)}
          save={saveCategory}
        />
      ) : null}
      {tab === "stations" ? (
        <NamePanel
          label="Station"
          names={stations.map((row) => row.name)}
          save={saveStation}
        />
      ) : null}
      {tab === "discounts" ? (
        <DiscountPanel
          rules={discountDrafts}
          items={itemDrafts.map((item) => ({ id: item.id, name: item.name }))}
          categories={categories}
        />
      ) : null}
      {tab === "import" ? <ImportPanel /> : null}
    </VStack>
  );
}

function NamePanel({
  label,
  names,
  save,
}: {
  label: string;
  names: string[];
  save: (input: {
    id: string | null;
    name: string;
  }) => Promise<{ error: string | null }>;
}) {
  const [name, setName] = useState("");
  const [message, setMessage] = useState<string | null>(null);
  const [isPending, startTransition] = useTransition();
  return (
    <SectionCard title={label}>
      {names.map((entry) => (
        <Text key={entry}>{entry}</Text>
      ))}
      <TextInput label={`${label} name`} value={name} onChange={setName} />
      {message ? <Text>{message}</Text> : null}
      <Button
        label={`Save ${label.toLowerCase()}`}
        variant="primary"
        isLoading={isPending}
        onClick={() =>
          startTransition(async () => {
            const result = await save({ id: null, name });
            setMessage(result.error ?? `${label} saved.`);
          })
        }
      />
    </SectionCard>
  );
}

function DiscountPanel({
  rules,
  items,
  categories,
}: {
  rules: DiscountDraft[];
  items: { id: string; name: string }[];
  categories: { id: string; name: string }[];
}) {
  const [ruleId, setRuleId] = useState<string | null>(null);
  const [name, setName] = useState("");
  const [kind, setKind] = useState<"percent" | "flat">("percent");
  const [amount, setAmount] = useState("");
  const [scope, setScope] = useState<"item" | "category" | "bill">("bill");
  const [menuItemId, setMenuItemId] = useState<string | null>(null);
  const [categoryId, setCategoryId] = useState<string | null>(null);
  const [startMinute, setStartMinute] = useState("");
  const [endMinute, setEndMinute] = useState("");
  const [approval, setApproval] = useState(false);
  const [cashierCap, setCashierCap] = useState("");
  const [message, setMessage] = useState<string | null>(null);
  const [isPending, startTransition] = useTransition();
  return (
    <SectionCard title="Discount">
      <Selector
        label="Edit discount"
        hasClear
        options={rules.map((rule) => ({ value: rule.id, label: rule.name }))}
        value={ruleId}
        onChange={(value) => {
          setRuleId(value);
          const rule = rules.find((row) => row.id === value);
          if (!rule) {
            return;
          }
          setName(rule.name);
          setKind(rule.kind);
          setAmount(
            rule.kind === "percent"
              ? formatPercent(rule.percentBp ?? 0)
              : formatRupeesInput(rule.flatPaise ?? 0),
          );
          setScope(rule.scope);
          setMenuItemId(rule.menuItemId);
          setCategoryId(rule.categoryId);
          setStartMinute(
            rule.startMinute === null ? "" : formatTime(rule.startMinute),
          );
          setEndMinute(
            rule.endMinute === null ? "" : formatTime(rule.endMinute),
          );
          setApproval(rule.requiresManagerApproval);
          setCashierCap(
            rule.cashierMaxPaise === null
              ? ""
              : formatRupeesInput(rule.cashierMaxPaise),
          );
        }}
      />
      <TextInput label="Discount name" value={name} onChange={setName} />
      <Selector
        label="Kind"
        options={[
          { value: "percent", label: "Percent" },
          { value: "flat", label: "Flat rupees" },
        ]}
        value={kind}
        onChange={(value) => {
          if (value === "percent" || value === "flat") {
            setKind(value);
          }
        }}
      />
      {kind === "percent" ? (
        <PercentInput label="Discount" value={amount} onChange={setAmount} />
      ) : (
        <MoneyInput label="Discount" value={amount} onChange={setAmount} />
      )}
      <Selector
        label="Scope"
        options={[
          { value: "bill", label: "Bill" },
          { value: "item", label: "Item" },
          { value: "category", label: "Category" },
        ]}
        value={scope}
        onChange={(value) => {
          if (value === "bill" || value === "item" || value === "category") {
            setScope(value);
          }
        }}
      />
      {scope === "item" ? (
        <Selector
          label="Discount item"
          hasClear
          options={items.map((item) => ({ value: item.id, label: item.name }))}
          value={menuItemId}
          onChange={setMenuItemId}
        />
      ) : null}
      {scope === "category" ? (
        <Selector
          label="Discount category"
          hasClear
          options={categories.map((category) => ({
            value: category.id,
            label: category.name,
          }))}
          value={categoryId}
          onChange={setCategoryId}
        />
      ) : null}
      <TimeInput
        label="Start"
        value={startMinute}
        onChange={setStartMinute}
        description="Leave both blank for all day."
        isOptional
      />
      <TimeInput
        label="End"
        value={endMinute}
        onChange={setEndMinute}
        isOptional
      />
      <Switch
        label="Needs a manager"
        description="A cashier asks, and an owner or manager answers under Notifications. Owners and managers apply it at once."
        value={approval}
        onChange={setApproval}
      />
      <MoneyInput
        label="Cashier maximum"
        value={cashierCap}
        onChange={setCashierCap}
        isOptional
      />
      {message ? <Text>{message}</Text> : null}
      <Button
        label="Save discount"
        variant="primary"
        isLoading={isPending}
        onClick={() =>
          startTransition(async () => {
            const parsedAmount =
              kind === "percent" ? parsePercent(amount) : parseRupees(amount);
            const parsedStart =
              startMinute === "" ? null : parseTime(startMinute);
            const parsedEnd = endMinute === "" ? null : parseTime(endMinute);
            const parsedCap =
              cashierCap === "" ? null : parseRupees(cashierCap);
            if (parsedAmount === null) {
              setMessage(
                kind === "percent"
                  ? "Enter a discount percent, such as 10.00."
                  : "Enter a discount amount, such as 20.00.",
              );
              return;
            }
            if (
              (startMinute !== "" && parsedStart === null) ||
              (endMinute !== "" && parsedEnd === null)
            ) {
              setMessage("Enter times as HH:MM, such as 09:30.");
              return;
            }
            if (cashierCap !== "" && parsedCap === null) {
              setMessage("Enter the cashier maximum in rupees, such as 50.00.");
              return;
            }
            const result = await saveDiscount({
              id: ruleId,
              name,
              kind,
              percentBp: kind === "percent" ? parsedAmount : null,
              flatPaise: kind === "flat" ? parsedAmount : null,
              scope,
              menuItemId: scope === "item" ? menuItemId : null,
              categoryId: scope === "category" ? categoryId : null,
              validFrom: null,
              validUntil: null,
              startMinute: parsedStart,
              endMinute: parsedEnd,
              requiresManagerApproval: approval,
              caps:
                parsedCap === null
                  ? []
                  : [{ role: "cashier", maxPaise: parsedCap }],
            });
            setMessage(result.error ?? "Discount saved.");
          })
        }
      />
    </SectionCard>
  );
}

function ImportPanel() {
  const [file, setFile] = useState<File | null>(null);
  const [text, setText] = useState("");
  const [rows, setRows] = useState<
    { index: number; itemName: string; errors: string[] }[]
  >([]);
  const [valid, setValid] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const [isPending, startTransition] = useTransition();
  return (
    <SectionCard title="Import">
      <FileInput
        label="CSV file"
        value={file}
        onChange={(next) => {
          const chosen = next instanceof File ? next : null;
          setFile(chosen);
          setValid(false);
          if (!chosen) {
            setText("");
            return;
          }
          void chosen.text().then(setText);
        }}
        accept="text/csv,text/plain"
      />
      <Button
        label="Preview import"
        variant="secondary"
        isLoading={isPending}
        onClick={() =>
          startTransition(async () => {
            const result = await previewMenuCsv(text);
            setMessage(result.error);
            setRows(result.rows);
            setValid(result.valid);
          })
        }
      />
      <Table
        data={rows.map((row) => ({
          id: String(row.index),
          item: row.itemName || `Row ${row.index + 1}`,
          errors: row.errors.length === 0 ? "Ready" : row.errors.join(" "),
        }))}
        idKey="id"
        columns={[
          { key: "item", header: "Item" },
          { key: "errors", header: "Preview" },
        ]}
      />
      <Button
        label="Import rows"
        variant="primary"
        isDisabled={!valid}
        onClick={() =>
          startTransition(async () => {
            const result = await importMenuCsv(text);
            setMessage(
              result.error ?? `Imported ${result.imported ?? 0} rows.`,
            );
          })
        }
      />
      <Button
        label="Export CSV"
        variant="secondary"
        onClick={() =>
          startTransition(async () => {
            const result = await exportMenuCsv();
            if (result.error || !result.csv) {
              setMessage(result.error ?? "Export failed.");
              return;
            }
            const saved = await saveText(result.csv, "menu.csv", "text/csv");
            setMessage(saved.error ?? saved.message);
          })
        }
      />
      {message ? <Text>{message}</Text> : null}
    </SectionCard>
  );
}
