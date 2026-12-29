"use client";

import { Avatar } from "@astryxdesign/core/Avatar";
import { HStack } from "@astryxdesign/core/Stack";
import { Table, useTableSelection } from "@astryxdesign/core/Table";
import { Text } from "@astryxdesign/core/Text";
import { useState } from "react";

import { StatusPill, type StockStatus } from "@/components/staff/status-pill";

export type DataTableRow = {
  id: string;
  name: string;
  detail: string;
  status: StockStatus;
};

export function DataTable({ rows }: { rows: DataTableRow[] }) {
  const [selected, setSelected] = useState<string[]>([]);
  const selection = useTableSelection<DataTableRow>({
    getIsItemSelected: (item) => selected.includes(item.id),
    onSelectItem: ({ item, isSelected }) => {
      setSelected((current) =>
        isSelected
          ? [...current, item.id]
          : current.filter((id) => id !== item.id),
      );
    },
    onSelectAll: ({ isAllSelected }) => {
      setSelected(isAllSelected ? rows.map((row) => row.id) : []);
    },
    getIsAllSelected: () => rows.length > 0 && selected.length === rows.length,
    getIsIndeterminate: () =>
      selected.length > 0 && selected.length < rows.length,
    getRowLabel: (item) => item.name,
  });

  return (
    <Table
      data={rows}
      idKey="id"
      isStriped
      hasHover
      plugins={{ selection }}
      columns={[
        {
          key: "name",
          header: "Item",
          renderCell: (row) => (
            <HStack gap={2} vAlign="center">
              <Avatar name={row.name} size={36} />
              <Text>{row.name}</Text>
            </HStack>
          ),
        },
        { key: "detail", header: "Detail" },
        {
          key: "status",
          header: "Status",
          renderCell: (row) => <StatusPill status={row.status} />,
        },
      ]}
    />
  );
}
