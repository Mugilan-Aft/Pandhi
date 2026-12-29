"use client";

import { Bar, BarChart, CartesianGrid, Tooltip, XAxis, YAxis } from "recharts";

export function MixChart({
  rows,
}: {
  rows: { label: string; amountPaise: number }[];
}) {
  return (
    <BarChart
      width={480}
      height={240}
      data={rows.map((row) => ({
        label: row.label,
        rupees: row.amountPaise / 100,
      }))}
    >
      <CartesianGrid stroke="var(--color-border)" />
      <XAxis dataKey="label" />
      <YAxis />
      <Tooltip />
      <Bar dataKey="rupees" fill="var(--color-text-primary)" />
    </BarChart>
  );
}
