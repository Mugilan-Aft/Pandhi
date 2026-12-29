export type MenuCsvRow = Record<string, string>;

const REQUIRED_HEADERS = ["item_name", "station"] as const;

/**
 * Items have one price. `price_paise` is the simple column; the older
 * `variant_price_paise` still works. The database import keeps reading the
 * variant columns, so each row is normalised onto them here.
 */
const PRICE_HEADERS = ["price_paise", "variant_price_paise"] as const;
const DEFAULT_VARIANT = "Regular";

export function parseMenuCsv(
  text: string,
): { rows: MenuCsvRow[] } | { error: string } {
  const lines = text
    .replace(/^\uFEFF/, "")
    .split(/\r?\n/)
    .filter((line) => line.trim() !== "");
  if (lines.length < 2) {
    return { error: "Add a header row and one item." };
  }
  const headers = splitCsvLine(lines[0]).map((header) => header.trim());
  const missing: string[] = REQUIRED_HEADERS.filter(
    (header) => !headers.includes(header),
  );
  if (!PRICE_HEADERS.some((header) => headers.includes(header))) {
    missing.push("price_paise");
  }
  if (missing.length > 0) {
    return { error: `Missing columns: ${missing.join(", ")}.` };
  }
  const rows = lines.slice(1).map((line) => {
    const cells = splitCsvLine(line);
    const row: MenuCsvRow = {};
    headers.forEach((header, index) => {
      row[header] = (cells[index] ?? "").trim();
    });
    if (!row.variant_price_paise && row.price_paise !== undefined) {
      row.variant_price_paise = row.price_paise;
    }
    if (!row.variant_name) {
      row.variant_name = DEFAULT_VARIANT;
    }
    return row;
  });
  return { rows };
}

function splitCsvLine(line: string): string[] {
  const cells: string[] = [];
  let current = "";
  let quoted = false;
  for (let index = 0; index < line.length; index += 1) {
    const char = line[index];
    if (char === '"') {
      if (quoted && line[index + 1] === '"') {
        current += '"';
        index += 1;
      } else {
        quoted = !quoted;
      }
    } else if (char === "," && !quoted) {
      cells.push(current);
      current = "";
    } else {
      current += char;
    }
  }
  cells.push(current);
  return cells;
}
