"use client";

import { Button } from "@astryxdesign/core/Button";
import { DropdownMenu } from "@astryxdesign/core/DropdownMenu";
import { Icon } from "@astryxdesign/core/Icon";
import { Text } from "@astryxdesign/core/Text";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Table } from "@astryxdesign/core/Table";
import { useRouter } from "next/navigation";
import { useState } from "react";

import { DashboardSkeleton } from "@/app/(staff)/admin/dashboard/dashboard-skeleton";
import { ItemsRadar } from "@/app/(staff)/admin/dashboard/items-radar";
import { SalesChart } from "@/app/(staff)/admin/dashboard/sales-chart";
import { ScoreGauge } from "@/app/(staff)/admin/dashboard/score-gauge";
import { SectionCard } from "@/components/staff/section-card";
import { ChoiceButtons } from "@/components/staff/choice-buttons";
import { StatCard } from "@/components/staff/stat-card";
import { formatRupees } from "@/lib/money/format";
import { loadDashboardBoard, solveComplaint } from "@/lib/reports/actions";
import { formatChangePercent } from "@/lib/reports/format";
import {
  boardRanges,
  type BoardRange,
  type DashboardBoard,
} from "@/lib/reports/schema";
import { DateField } from "@/components/staff/date-field";

const rangeOptions = [
  { value: "day", label: "Day" },
  { value: "month", label: "Month" },
  { value: "year", label: "Year" },
  { value: "all", label: "All" },
  { value: "custom", label: "Custom" },
] as const;

function isRange(value: string): value is BoardRange {
  return boardRanges.some((range) => range === value);
}

function TransactionMenu({ billNo }: { billNo: string }) {
  const router = useRouter();
  return (
    <DropdownMenu
      button={{
        label: `Actions for ${billNo}`,
        tooltip: `Actions for ${billNo}`,
        variant: "secondary",
        size: "sm",
        isIconOnly: true,
        icon: <Icon icon="moreHorizontal" size="sm" />,
      }}
      items={[
        {
          label: "View in reports",
          onClick: () => router.push("/admin/reports"),
        },
      ]}
    />
  );
}

export function DashboardBoardView({ initial }: { initial: DashboardBoard }) {
  const [board, setBoard] = useState(initial);
  const [range, setRange] = useState<BoardRange>(initial.range);
  const [customFrom, setCustomFrom] = useState(initial.from);
  const [customTo, setCustomTo] = useState(initial.to);
  const [category, setCategory] = useState("all");
  const [busy, setBusy] = useState(false);
  const [solving, setSolving] = useState<string | null>(null);
  const [message, setMessage] = useState<string | null>(null);

  async function load(
    nextRange: BoardRange,
    from: string | null,
    to: string | null,
    showSkeleton = true,
  ) {
    if (showSkeleton) {
      setBusy(true);
    }
    const loaded = await loadDashboardBoard({ range: nextRange, from, to });
    if (showSkeleton) {
      setBusy(false);
    }
    if ("error" in loaded && loaded.error) {
      setMessage(loaded.error);
      return;
    }
    if ("board" in loaded && loaded.board) {
      setBoard(loaded.board);
      setCategory("all");
      setMessage(null);
    }
  }

  function chooseRange(value: string) {
    if (!isRange(value) || value === range) {
      return;
    }
    setRange(value);
    if (value === "custom") {
      setCustomFrom(board.from);
      setCustomTo(board.to);
      void load("custom", board.from, board.to);
      return;
    }
    void load(value, null, null);
  }

  function applyCustom(from: string, to: string) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(from) || !/^\d{4}-\d{2}-\d{2}$/.test(to)) {
      return;
    }
    if (from > to) {
      setMessage("Choose a date range.");
      return;
    }
    void load("custom", from, to);
  }

  async function solve(source: "feedback" | "bill", id: string) {
    setSolving(id);
    const result = await solveComplaint({ source, id });
    setSolving(null);
    if ("error" in result && result.error) {
      setMessage(result.error);
      return;
    }
    await load(
      range,
      range === "custom" ? customFrom : null,
      range === "custom" ? customTo : null,
      false,
    );
  }

  const quiet =
    board.revenuePaise === 0 &&
    board.openOrders === 0 &&
    board.todayBillCount === 0;
  const transactions =
    category === "all"
      ? board.transactions
      : board.transactions.filter((row) => row.categories.includes(category));

  function progressCard() {
    return (
      <StatCard
        label="On Progress"
        value={String(board.openOrders)}
        suffix="Orders"
      />
    );
  }

  return (
    <VStack gap={2} className="dash-board">
      {message ? <Text>{message}</Text> : null}
      {busy ? (
        <DashboardSkeleton />
      ) : (
        <VStack gap={2} width="100%" className="dash-stack">
          <HStack gap={2} vAlign="stretch" width="100%" className="dash-stats">
            <StatCard
              label="Total Revenue"
              value={formatRupees(board.revenuePaise)}
              hint={formatChangePercent(board.revenueChangePercent)}
              action={
                <Button
                  label="Details"
                  href="/admin/reports"
                  variant="secondary"
                  size="sm"
                />
              }
            />
            {progressCard()}
            <StatCard
              label="Today Sales"
              value={String(board.todayBillCount)}
              hint={formatChangePercent(board.todayBillChangePercent)}
            />
            {progressCard()}
          </HStack>
          {quiet ? (
            <Text>No open orders and no settled bills in this range.</Text>
          ) : null}
          <HStack gap={2} vAlign="stretch" width="100%" className="dash-mid">
            <SectionCard
              className="dash-chart"
              title="Sales Statistic"
              action={
                <ChoiceButtons
                  label="Sales range"
                  value={range}
                  onChange={chooseRange}
                  options={rangeOptions}
                />
              }
            >
              {range === "custom" ? (
                <HStack gap={2} wrap="wrap">
                  <DateField
                    label="From"
                    value={customFrom}
                    onChange={(value) => {
                      setCustomFrom(value);
                      applyCustom(value, customTo);
                    }}
                  />
                  <DateField
                    label="To"
                    value={customTo}
                    onChange={(value) => {
                      setCustomTo(value);
                      applyCustom(customFrom, value);
                    }}
                  />
                </HStack>
              ) : null}
              {board.categories.length === 0 ? (
                <Text>No settled sales in this range.</Text>
              ) : (
                <SalesChart
                  categories={board.categories}
                  points={board.points}
                />
              )}
            </SectionCard>
            <SectionCard className="dash-chart" title="Score">
              {board.score === null && board.complaints.length === 0 ? (
                <Text>No ratings in this range.</Text>
              ) : (
                <HStack gap={2} vAlign="center" hAlign="between" width="100%">
                  <Text>
                    {board.complaintCount}/{board.orderCount} order Complains
                  </Text>
                  <ScoreGauge score={board.score ?? 0} />
                </HStack>
              )}
              {board.complaints.length === 0 ? (
                <Text>No open complaints.</Text>
              ) : (
                <VStack gap={2}>
                  {board.complaints.map((complaint) => (
                    <HStack
                      key={`${complaint.source}-${complaint.id}`}
                      hAlign="between"
                      vAlign="center"
                      gap={2}
                    >
                      <VStack gap={1}>
                        <Text weight="bold">{complaint.title}</Text>
                        <Text>{complaint.detail}</Text>
                      </VStack>
                      <Button
                        label="Solve"
                        variant="primary"
                        size="sm"
                        isDisabled={solving === complaint.id}
                        onClick={() =>
                          void solve(complaint.source, complaint.id)
                        }
                      />
                    </HStack>
                  ))}
                </VStack>
              )}
            </SectionCard>
          </HStack>
          <HStack gap={2} vAlign="stretch" width="100%" className="dash-low">
            <SectionCard className="dash-panel" title="Items Performance">
              {board.items.length === 0 ? (
                <Text>No items sold in this range.</Text>
              ) : (
                <ItemsRadar items={board.items} />
              )}
            </SectionCard>
            <SectionCard
              className="dash-panel"
              title="Recent Transaction"
              action={
                <ChoiceButtons
                  label="Transaction category"
                  value={category}
                  onChange={setCategory}
                  options={[
                    { value: "all", label: "All" },
                    ...board.categories.map((name) => ({
                      value: name,
                      label: name,
                    })),
                  ]}
                />
              }
            >
              {transactions.length === 0 ? (
                <Text>
                  {board.transactions.length === 0
                    ? "No transactions in this range."
                    : "No transactions in this category."}
                </Text>
              ) : (
                <Table
                  aria-label="Recent transactions"
                  data={transactions}
                  idKey="id"
                  isStriped
                  columns={[
                    {
                      key: "customerName",
                      header: "Customer",
                      renderCell: (row) => row.customerName,
                    },
                    {
                      key: "phone",
                      header: "Phone",
                      renderCell: (row) => row.phone ?? "Not set",
                    },
                    {
                      key: "items",
                      header: "Items",
                      renderCell: (row) => row.items || "No items",
                    },
                    {
                      key: "value",
                      header: "Value",
                      renderCell: (row) => formatRupees(row.totalPaise),
                    },
                    {
                      key: "actions",
                      header: "Actions",
                      renderCell: (row) => (
                        <TransactionMenu billNo={row.billNo} />
                      ),
                    },
                  ]}
                />
              )}
            </SectionCard>
          </HStack>
        </VStack>
      )}
    </VStack>
  );
}
