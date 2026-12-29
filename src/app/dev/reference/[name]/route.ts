import { readFile } from "node:fs/promises";
import path from "node:path";
import { notFound } from "next/navigation";

const references = new Set([
  "ref-pos-coffee",
  "ref-pos-tea",
  "ref-pos-snacks",
  "ref-dashboard",
]);

export async function GET(
  _request: Request,
  context: { params: Promise<{ name: string }> },
) {
  if (process.env.NODE_ENV === "production") {
    notFound();
  }
  const { name } = await context.params;
  if (!references.has(name)) {
    notFound();
  }
  const file = path.join(
    process.cwd(),
    "docs",
    "design-reference",
    `${name}.png`,
  );
  const bytes = await readFile(file);
  return new Response(bytes, {
    headers: {
      "content-type": "image/png",
      "cache-control": "no-store",
    },
  });
}
