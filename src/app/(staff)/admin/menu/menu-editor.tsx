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
