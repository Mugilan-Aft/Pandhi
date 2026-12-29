"use client";

import { Button } from "@astryxdesign/core/Button";
import { FileInput } from "@astryxdesign/core/FileInput";
import { Selector } from "@astryxdesign/core/Selector";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Table } from "@astryxdesign/core/Table";
import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useState } from "react";

import {
  decideExpense,
  saveExpense,
  saveExpenseCategory,
  saveExpensePolicy,
  uploadExpenseAttachment,
} from "@/lib/expenses/actions";
import type { ExpenseDirectory } from "@/lib/expenses/schema";
import { DateField } from "@/components/staff/date-field";
import { CardGrid, FormGrid, FormGridFull } from "@/components/staff/form-grid";
import { SectionCard } from "@/components/staff/section-card";
import { displayDate } from "@/lib/reports/date-range";
import { formatPaise, paiseInput } from "@/lib/money/format";

const modes = [
  { value: "cash", label: "Cash" },
  { value: "card", label: "Card" },
  { value: "upi", label: "UPI" },
  { value: "other", label: "Other" },
];

const repeats = [
  { value: "none", label: "Once" },
  { value: "daily", label: "Daily" },
  { value: "weekly", label: "Weekly" },
  { value: "monthly", label: "Monthly" },
];

export function ExpensesDesk({
  initial,
  isManager,
  shiftId,
}: {
  initial: ExpenseDirectory;
  isManager: boolean;
  shiftId: string | null;
}) {
  const [categoryId, setCategoryId] = useState<string | null>(
    initial.categories[0]?.id ?? null,
  );
  const [vendorId, setVendorId] = useState<string | null>(null);
  const [amount, setAmount] = useState("");
  const [mode, setMode] = useState("cash");
  const [note, setNote] = useState("");
  const [recurrence, setRecurrence] = useState("none");
  const [nextDue, setNextDue] = useState("");
  const [fromDrawer, setFromDrawer] = useState(false);
  const [categoryName, setCategoryName] = useState("");
  const [limit, setLimit] = useState(paiseInput(initial.approvalLimitPaise));
  const [attachmentFor, setAttachmentFor] = useState<string | null>(null);
  const [file, setFile] = useState<File | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const [isBusy, setIsBusy] = useState(false);

  return (
    <VStack gap={4}>
      <Text>
        Amounts above {formatPaise(initial.approvalLimitPaise)} wait for a
        manager. Approved cash taken from the open shift reduces expected cash.
      </Text>
      {message ? <Text>{message}</Text> : null}
      <Table
        data={initial.expenses}
        idKey="id"
        columns={[
          {
            key: "businessDate",
            header: "Date",
            renderCell: (row) => displayDate(row.businessDate),
          },
          { key: "categoryName", header: "Category" },
          {
            key: "amountPaise",
            header: "Amount",
            renderCell: (row) => formatPaise(row.amountPaise),
          },
          { key: "paymentMode", header: "Mode" },
          { key: "status", header: "Status" },
          {
            key: "recurrence",
            header: "Repeats",
            renderCell: (row) => (row.isTemplate ? row.recurrence : "Once"),
          },
        ]}
      />
      <CardGrid>
        <SectionCard title="New expense">
          <FormGrid>
            <Selector
              label="Category"
              hasClear
              options={initial.categories
                .filter((category) => category.active)
                .map((category) => ({
                  value: category.id,
                  label: category.name,
                }))}
              value={categoryId}
              onChange={setCategoryId}
            />
            <Selector
              label="Vendor"
              hasClear
              options={initial.vendors.map((vendor) => ({
                value: vendor.id,
                label: vendor.name,
              }))}
              value={vendorId}
              onChange={setVendorId}
            />
            <TextInput
              label="Amount, rupees"
              value={amount}
              onChange={setAmount}
              inputMode="decimal"
            />
            <Selector
              label="Payment mode"
              options={modes}
              value={mode}
              onChange={(value) => {
                if (value) {
                  setMode(value);
                }
              }}
            />
            <Selector
              label="Repeats"
              options={repeats}
              value={recurrence}
              onChange={(value) => {
                if (value) {
                  setRecurrence(value);
                }
              }}
            />
            {recurrence !== "none" ? (
              <DateField
                label="Next due"
                value={nextDue}
                onChange={setNextDue}
                isRequired
              />
            ) : null}
            <FormGridFull>
              <TextInput
                label="Note"
                value={note}
                onChange={setNote}
                isOptional
              />
            </FormGridFull>
          </FormGrid>
          <HStack gap={2} wrap="wrap">
            <Button
              label={
                fromDrawer ? "Take from the open shift" : "Not from the drawer"
              }
              variant={fromDrawer ? "primary" : "secondary"}
              isDisabled={!shiftId || mode !== "cash" || recurrence !== "none"}
              onClick={() => setFromDrawer((current) => !current)}
            />
            <Button
              label="Save expense"
              variant="primary"
              isDisabled={isBusy || !categoryId}
              onClick={() => {
                if (!categoryId) {
                  return;
                }
                setIsBusy(true);
                void saveExpense({
                  categoryId,
                  amountRupees: amount,
                  paymentMode: mode,
                  vendorId,
                  shiftId: fromDrawer ? shiftId : null,
                  note,
                  recurrence,
                  nextDueOn: nextDue,
                }).then((result) => {
                  setIsBusy(false);
                  setMessage(
                    result.error ??
                      "Expense saved. Reload to see it in the list.",
                  );
                });
              }}
            />
          </HStack>
        </SectionCard>
        <SectionCard title="Attachment">
          <FormGrid>
            <Selector
              label="Expense for an attachment"
              hasClear
              options={initial.expenses.map((expense) => ({
                value: expense.id,
                label: `${expense.categoryName}, ${formatPaise(expense.amountPaise)}, ${expense.status}`,
              }))}
              value={attachmentFor}
              onChange={setAttachmentFor}
            />
            <FileInput
              label="Attachment"
              value={file}
              onChange={(next) => {
                setFile(next instanceof File ? next : null);
              }}
              accept="image/jpeg,image/png,image/webp,application/pdf"
              isOptional
            />
          </FormGrid>
          <HStack gap={2}>
            <Button
              label="Upload attachment"
              variant="secondary"
              isDisabled={isBusy || !attachmentFor || !file}
              onClick={() => {
                if (!attachmentFor || !file) {
                  return;
                }
                setIsBusy(true);
                void uploadExpenseAttachment({
                  expenseId: attachmentFor,
                  file,
                }).then((result) => {
                  setIsBusy(false);
                  setMessage(result.error ?? "Attachment saved.");
                });
              }}
            />
          </HStack>
        </SectionCard>
        {isManager ? (
          <SectionCard title="Approvals">
            <FormGrid>
              <TextInput
                label="Approve automatically up to, rupees"
                value={limit}
                onChange={setLimit}
                inputMode="decimal"
              />
            </FormGrid>
            <HStack gap={2}>
              <Button
                label="Save limit"
                variant="secondary"
                isDisabled={isBusy}
                onClick={() => {
                  setIsBusy(true);
                  void saveExpensePolicy(limit).then((result) => {
                    setIsBusy(false);
                    setMessage(result.error ?? "Approval limit saved.");
                  });
                }}
              />
            </HStack>
            <FormGrid>
              <TextInput
                label="New category"
                value={categoryName}
                onChange={setCategoryName}
              />
            </FormGrid>
            <HStack gap={2}>
              <Button
                label="Add category"
                variant="secondary"
                isDisabled={isBusy}
                onClick={() => {
                  setIsBusy(true);
                  void saveExpenseCategory({
                    categoryId: null,
                    name: categoryName,
                    active: true,
                  }).then((result) => {
                    setIsBusy(false);
                    setMessage(
                      result.error ?? "Category saved. Reload to use it.",
                    );
                  });
                }}
              />
            </HStack>
            {initial.expenses
              .filter((expense) => expense.status === "pending")
              .map((expense) => (
                <VStack key={expense.id} gap={1}>
                  <Text>
                    {expense.categoryName}, {formatPaise(expense.amountPaise)},{" "}
                    {expense.paymentMode}
                  </Text>
                  <Button
                    label={`Approve ${expense.categoryName}`}
                    variant="primary"
                    isDisabled={isBusy}
                    onClick={() => {
                      setIsBusy(true);
                      void decideExpense({
                        expenseId: expense.id,
                        approve: true,
                      }).then((result) => {
                        setIsBusy(false);
                        setMessage(result.error ?? "Expense approved.");
                      });
                    }}
                  />
                  <Button
                    label={`Reject ${expense.categoryName}`}
                    variant="destructive"
                    isDisabled={isBusy}
                    onClick={() => {
                      setIsBusy(true);
                      void decideExpense({
                        expenseId: expense.id,
                        approve: false,
                      }).then((result) => {
                        setIsBusy(false);
                        setMessage(result.error ?? "Expense rejected.");
                      });
                    }}
                  />
                </VStack>
              ))}
          </SectionCard>
        ) : null}
      </CardGrid>
    </VStack>
  );
}
