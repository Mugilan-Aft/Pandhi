"use client";

import {
  PolarAngleAxis,
  PolarGrid,
  PolarRadiusAxis,
  Radar,
  RadarChart,
  ResponsiveContainer,
  Tooltip,
} from "recharts";

import type { DashboardBoard } from "@/lib/reports/schema";

export function ItemsRadar({ items }: { items: DashboardBoard["items"] }) {
  return (
    <ResponsiveContainer width="100%" height={180}>
      <RadarChart data={items}>
        <PolarGrid stroke="var(--color-border)" />
        <PolarAngleAxis
          dataKey="name"
          tick={{ fill: "var(--color-text-secondary)", fontSize: 12 }}
        />
        <PolarRadiusAxis tick={false} axisLine={false} />
        <Tooltip />
        <Radar
          name="Units"
          dataKey="units"
          stroke="var(--color-accent)"
          fill="var(--color-accent)"
          fillOpacity={0.35}
        />
      </RadarChart>
    </ResponsiveContainer>
  );
}
