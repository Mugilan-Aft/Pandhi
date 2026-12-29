"use client";

import { Card } from "@astryxdesign/core/Card";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import {
  CartesianGrid,
  Line,
  LineChart,
  ResponsiveContainer,
  Tooltip,
  XAxis,
  YAxis,
} from "recharts";

import { formatRupees } from "@/lib/money/format";
import { formatChangePercent } from "@/lib/reports/format";
import type { DashboardBoard } from "@/lib/reports/schema";

const seriesColors = [
  "var(--color-accent)",
  "var(--color-chart-yellow)",
  "var(--color-error)",
];

type ChartRow = Record<string, string | number | null>;

function SalesTooltip({
  active,
  label,
  payload,
  categories,
}: {
  active?: boolean;
  label?: string | number;
  payload?: ReadonlyArray<{ payload?: ChartRow }>;
  categories: readonly string[];
}) {
  if (!active || !payload?.length) {
    return null;
  }
  const row = payload[0]?.payload;
  if (!row) {
    return null;
  }
  return (
    <Card padding={3}>
      <VStack gap={1}>
        <Text weight="bold">{String(label ?? row.label ?? "")}</Text>
        {categories.map((name, index) => {
          const paise = row[`paise${index}`];
          const change = row[`change${index}`];
          return (
            <Text key={name}>
              {name} {typeof paise === "number" ? formatRupees(paise) : ""}{" "}
              {formatChangePercent(typeof change === "number" ? change : null)}
            </Text>
          );
        })}
      </VStack>
    </Card>
  );
}

export function SalesChart({
  categories,
  points,
}: {
  categories: DashboardBoard["categories"];
  points: DashboardBoard["points"];
}) {
  const rows: ChartRow[] = points.map((point) => {
    const row: ChartRow = { label: point.label };
    categories.forEach((_, index) => {
      row[`paise${index}`] = point.amounts[index] ?? 0;
      row[`change${index}`] = point.changes[index] ?? null;
    });
    return row;
  });

  return (
    <VStack gap={1} width="100%">
      <HStack gap={2} vAlign="center">
        {categories.map((name, index) => (
          <HStack key={name} gap={1} vAlign="center">
            <svg width="8" height="8" aria-hidden="true">
              <circle
                cx="4"
                cy="4"
                r="4"
                fill={seriesColors[index] ?? seriesColors[0]}
              />
            </svg>
            <Text>{name}</Text>
          </HStack>
        ))}
      </HStack>
      <ResponsiveContainer width="100%" height={168}>
        <LineChart
          data={rows}
          margin={{ top: 4, right: 8, left: 4, bottom: 0 }}
        >
          <CartesianGrid
            vertical
            horizontal={false}
            stroke="var(--color-border)"
            strokeDasharray="2 6"
          />
          <XAxis
            dataKey="label"
            tick={{ fill: "var(--color-text-secondary)", fontSize: 12 }}
            axisLine={false}
            tickLine={false}
          />
          <YAxis
            tickFormatter={(value: number) => formatRupees(value)}
            tick={{ fill: "var(--color-text-secondary)", fontSize: 12 }}
            axisLine={false}
            tickLine={false}
            width={88}
          />
          <Tooltip
            content={(props) => (
              <SalesTooltip
                active={props.active}
                label={props.label}
                payload={props.payload as ReadonlyArray<{ payload?: ChartRow }>}
                categories={categories}
              />
            )}
          />
          {categories.map((name, index) => (
            <Line
              key={name}
              name={name}
              type="monotone"
              dataKey={`paise${index}`}
              stroke={seriesColors[index] ?? seriesColors[0]}
              strokeWidth={2}
              dot={false}
            />
          ))}
        </LineChart>
      </ResponsiveContainer>
    </VStack>
  );
}
