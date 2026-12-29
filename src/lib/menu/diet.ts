import type { Database } from "@/lib/db/database.types";

type Diet = Database["public"]["Enums"]["diet_kind"];

const labels: Record<Diet, string> = {
  veg: "Veg",
  non_veg: "Non-veg",
  egg: "Egg",
};

/** The one wording for a dish's diet, everywhere it is shown. */
export function dietLabel(diet: string | null | undefined): string {
  return diet && diet in labels ? labels[diet as Diet] : "";
}
