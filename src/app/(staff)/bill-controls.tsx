"use client";

import { Button } from "@astryxdesign/core/Button";
import { Selector } from "@astryxdesign/core/Selector";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useState, useTransition } from "react";

import {
  reissueBill,
  requestBillAction,
  returnBill,
  voidBill,
} from "@/lib/billing/actions";
import { AppDialog } from "@/components/staff/app-dialog";

const reasonOptions = [
  { value: "wrong_item", label: "Wrong item" },
  { value: "wrong_table", label: "Wrong table" },
  { value: "customer_changed_mind", label: "Customer changed their mind" },
  { value: "quality", label: "Quality" },
  { value: "duplicate", label: "Duplicate" },
  { value: "other", label: "Other" },
];

export type BillActorRole = "owner" | "manager" | "cashier";

type Control = "edit" | "return" | "delete";

const controlAction = {
  edit: "edit",
  return: "return",
  delete: "void",
} as const;

export function BillControls({
  billId,
  role,
  actions,
}: {
  billId: string;
  role: BillActorRole;
  actions: readonly Control[];
}) {
  const [open, setOpen] = useState<Control | null>(null);
  const [reasonCode, setReasonCode] = useState<string | null>("wrong_item");
  const [reason, setReason] = useState("");
  const [message, setMessage] = useState<string | null>(null);
  const [pending, startTransition] = useTransition();
  const requests = role === "cashier";
  const isOther = reasonCode === "other";
  // A listed reason is the note; "Other" needs the staff member's own words.
  const note = isOther
    ? reason.trim()
    : (reasonOptions.find((option) => option.value === reasonCode)?.label ??
      "");
  const visibleActions = requests
    ? actions.filter((control) => control !== "delete")
    : actions;

  function label(control: Control): string {
    if (requests) {
      if (control === "edit") return "Request edit";
      if (control === "return") return "Request return";
      return "Request void";
    }
    if (control === "edit") return "Edit";
    if (control === "return") return "Return";
    return "Delete";
  }

  function submit() {
    if (!open || !reasonCode) {
      return;
    }
    const payload = {
      billId,
      reasonCode,
      reason: note,
    };
    startTransition(async () => {
      const result = requests
        ? await requestBillAction({
            billId,
            action: controlAction[open],
            reasonCode,
            reason: note,
          })
        : open === "edit"
          ? await reissueBill(payload)
          : open === "return"
            ? await returnBill(payload)
            : await voidBill(payload);
      if (result.error) {
        setMessage(result.error);
        return;
      }
      const linked =
        result.bill &&
        typeof result.bill === "object" &&
        "linked_bill_no" in result.bill &&
        typeof result.bill.linked_bill_no === "string"
          ? result.bill.linked_bill_no
          : null;
      setMessage(
        requests
          ? "Request sent to the owner and managers."
          : linked
            ? `Recorded. Linked bill ${linked}.`
            : "Recorded in the audit log.",
      );
      setOpen(null);
      setReason("");
    });
  }

  return (
    <VStack gap={2}>
      <HStack gap={2}>
        {visibleActions.map((control) => (
          <Button
            key={control}
            label={label(control)}
            variant={control === "delete" ? "destructive" : "secondary"}
            onClick={() => {
              setMessage(null);
              setOpen(control);
            }}
          />
        ))}
      </HStack>
      {message ? <Text>{message}</Text> : null}
      <AppDialog
        isOpen={open !== null}
        onOpenChange={(next) => {
          if (!next) {
            setOpen(null);
          }
        }}
        width={480}
        title={open ? label(open) : "Bill action"}
        footer={
          <>
            <Button label="Cancel" onClick={() => setOpen(null)} />
            <Button
              label={open ? label(open) : "Save"}
              variant={open === "delete" ? "destructive" : "primary"}
              isDisabled={pending || !reasonCode || note.length === 0}
              onClick={submit}
            />
          </>
        }
      >
        <VStack gap={3}>
          <Text>
            {requests
              ? "A manager approves this. The bill stays as it is until then."
              : "The reason, your name and the time are stored on the bill. Settled bills stay immutable."}
          </Text>
          <Selector
            label="Reason"
            hasClear
            options={reasonOptions}
            value={reasonCode}
            onChange={setReasonCode}
          />
          {isOther ? (
            <TextInput
              label="What happened"
              value={reason}
              onChange={setReason}
              description="Required for Other."
            />
          ) : null}
        </VStack>
      </AppDialog>
    </VStack>
  );
}
