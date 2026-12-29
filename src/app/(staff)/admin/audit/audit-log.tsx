"use client";

import { Button } from "@astryxdesign/core/Button";
import { Selector } from "@astryxdesign/core/Selector";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Table } from "@astryxdesign/core/Table";
import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useMemo, useState } from "react";

import { SectionCard } from "@/components/staff/section-card";
import { auditCsv } from "@/lib/audit/csv";
import { formatPaise } from "@/lib/money/format";
import { rupeesToPaise } from "@/lib/money/rupees";
import { DateField } from "@/components/staff/date-field";
import { saveText } from "@/lib/files/save-file";

export type AuditEvent = {
  id: string;
  at: string;
  action: string;
  reason: string;
  actorId: string;
  actorLabel: string;
  billNo: string;
  amountPaise: number | null;
  day: string;
};

export function AuditLog({
  events,
  actors,
  actions,
}: {
  events: AuditEvent[];
  actors: { value: string; label: string }[];
  actions: { value: string; label: string }[];
}) {
  const [actor, setActor] = useState<string | null>(null);
  const [action, setAction] = useState<string | null>(null);
  const [from, setFrom] = useState("");
  const [to, setTo] = useState("");
  const [amount, setAmount] = useState("");
  const [notice, setNotice] = useState<string | null>(null);

  const amountPaise = amount.trim() === "" ? null : rupeesToPaise(amount);

  const filtered = useMemo(
    () =>
      events.filter((event) => {
        if (actor && event.actorId !== actor) {
          return false;
        }
        if (action && event.action !== action) {
          return false;
        }
        if (from && event.day < from) {
          return false;
        }
        if (to && event.day > to) {
          return false;
        }
        if (amountPaise !== null && event.amountPaise !== amountPaise) {
          return false;
        }
        return true;
      }),
    [action, actor, amountPaise, events, from, to],
  );

  return (
    <SectionCard title="Filters">
      <HStack gap={2}>
        <Selector
          label="User"
          hasClear
          options={actors}
          value={actor}
          onChange={setActor}
        />
        <Selector
          label="Action"
          hasClear
          options={actions}
          value={action}
          onChange={setAction}
        />
      </HStack>
      <HStack gap={3} wrap="wrap" vAlign="start">
        <DateField
          label="From date"
          value={from}
          onChange={setFrom}
          isOptional
        />
        <DateField label="To date" value={to} onChange={setTo} isOptional />
        <VStack gap={1} className="audit-amount">
          <TextInput
            label="Amount"
            value={amount}
            onChange={setAmount}
            inputMode="decimal"
            placeholder="120.00"
            isOptional
          />
          <Text type="supporting">Exact rupees, for example 120.00</Text>
        </VStack>
      </HStack>
      <Button
        label="Export CSV"
        variant="secondary"
        onClick={() =>
          void saveText(
            auditCsv(
              filtered.map((event) => ({
                at: event.at,
                actor: event.actorLabel,
                action: event.action,
                reason: event.reason,
                billNo: event.billNo,
                amountPaise: event.amountPaise,
              })),
            ),
            "audit-log.csv",
            "text/csv;charset=utf-8",
          ).then((saved) => setNotice(saved.error ?? saved.message))
        }
      />
      {notice ? <Text>{notice}</Text> : null}
      {amount.trim() !== "" && amountPaise === null ? (
        <Text>Enter the amount as rupees, such as 120.00.</Text>
      ) : null}
      {filtered.length === 0 ? (
        <Text>No audit events match these filters.</Text>
      ) : (
        <Table
          data={filtered.map((event) => ({
            id: event.id,
            at: event.day,
            actor: event.actorLabel,
            action: event.action,
            reason: event.reason || "—",
            bill: event.billNo,
            amount:
              event.amountPaise === null ? "—" : formatPaise(event.amountPaise),
          }))}
          idKey="id"
          columns={[
            { key: "at", header: "Date" },
            { key: "actor", header: "User" },
            { key: "action", header: "Action" },
            { key: "bill", header: "Bill" },
            { key: "amount", header: "Amount" },
            { key: "reason", header: "Reason" },
          ]}
        />
      )}
    </SectionCard>
  );
}
