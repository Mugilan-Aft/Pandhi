/**
 * A ZIP of already-compressed files (PNG QR codes), stored without further
 * compression. Small enough not to need a library.
 */

const CRC_TABLE = Uint32Array.from({ length: 256 }, (_, index) => {
  let value = index;
  for (let bit = 0; bit < 8; bit += 1) {
    value = value & 1 ? (value >>> 1) ^ 0xedb88320 : value >>> 1;
  }
  return value >>> 0;
});

export function crc32(bytes: Uint8Array): number {
  let crc = 0xffffffff;
  for (const byte of bytes) {
    crc = (CRC_TABLE[(crc ^ byte) & 0xff] ?? 0) ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

export type ZipEntry = { name: string; bytes: Uint8Array };

/** Names that repeat get " (2)", " (3)"… so no file hides another. */
function uniqueNames(entries: readonly ZipEntry[]): string[] {
  const used = new Set<string>();
  return entries.map(({ name }) => {
    const dot = name.lastIndexOf(".");
    const stem = dot > 0 ? name.slice(0, dot) : name;
    const extension = dot > 0 ? name.slice(dot) : "";
    let candidate = name;
    for (let copy = 2; used.has(candidate.toLowerCase()); copy += 1) {
      candidate = `${stem} (${copy})${extension}`;
    }
    used.add(candidate.toLowerCase());
    return candidate;
  });
}

export function buildZip(
  entries: readonly ZipEntry[],
): Uint8Array<ArrayBuffer> {
  const encoder = new TextEncoder();
  const files = uniqueNames(entries).map((name, index) => {
    const bytes = entries[index].bytes;
    return { name: encoder.encode(name), bytes, crc: crc32(bytes) };
  });
  const size = files.reduce(
    (total, file) => total + 30 + 46 + file.name.length * 2 + file.bytes.length,
    22,
  );
  const out = new Uint8Array(size);
  const view = new DataView(out.buffer);
  const DOS_DATE = ((2026 - 1980) << 9) | (1 << 5) | 1;
  let at = 0;
  const offsets: number[] = [];

  /** Fields shared by the local header and the directory entry. */
  const common = (start: number, file: (typeof files)[number]) => {
    view.setUint16(start, 20, true);
    view.setUint16(start + 2, 0x0800, true); // UTF-8 names
    view.setUint16(start + 4, 0, true); // stored
    view.setUint16(start + 6, 0, true);
    view.setUint16(start + 8, DOS_DATE, true);
    view.setUint32(start + 10, file.crc, true);
    view.setUint32(start + 14, file.bytes.length, true);
    view.setUint32(start + 18, file.bytes.length, true);
    view.setUint16(start + 22, file.name.length, true);
  };

  for (const file of files) {
    offsets.push(at);
    view.setUint32(at, 0x04034b50, true);
    common(at + 4, file);
    out.set(file.name, at + 30);
    out.set(file.bytes, at + 30 + file.name.length);
    at += 30 + file.name.length + file.bytes.length;
  }
  const directory = at;
  files.forEach((file, index) => {
    view.setUint32(at, 0x02014b50, true);
    view.setUint16(at + 4, 20, true);
    common(at + 6, file);
    view.setUint32(at + 42, offsets[index] ?? 0, true);
    out.set(file.name, at + 46);
    at += 46 + file.name.length;
  });
  view.setUint32(at, 0x06054b50, true);
  view.setUint16(at + 8, files.length, true);
  view.setUint16(at + 10, files.length, true);
  view.setUint32(at + 12, at - directory, true);
  view.setUint32(at + 16, directory, true);
  return out;
}
