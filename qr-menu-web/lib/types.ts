export type Diet = "veg" | "non_veg" | "egg";

export type PublicAddon = {
  id: string;
  name: string;
  groupName: string;
  minSelect: number;
  maxSelect: number;
  pricePaise: number;
};

export type PublicItem = {
  id: string;
  variantId: string;
  name: string;
  diet: Diet;
  category: string;
  pricePaise: number;
  imageUrl: string | null;
  available: boolean;
  addons: PublicAddon[];
};

export type PublicMenu = {
  restaurantName: string;
  tableName: string;
  floorName: string | null;
  /** The room decides the prices. */
  area: "AC" | "Non-AC";
  items: PublicItem[];
};

export type OrderLine = {
  name: string;
  qty: number;
  lineTotalPaise: number;
};

export function statusLabel(state: string): string {
  if (state === "preparing") {
    return "Preparing";
  }
  if (state === "ready" || state === "served") {
    return "Served";
  }
  if (state === "settled") {
    return "Paid";
  }
  return "Placed";
}

export type PlacedOrder = {
  orderRef: string;
  billNo: string | null;
  state: string;
  /** True while an unhandled bill_requested event exists for this bill. */
  billRequested?: boolean;
  totalPaise: number;
  lines: OrderLine[];
};
