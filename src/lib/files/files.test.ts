import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";

import { loadImage, createCanvas } from "@napi-rs/canvas";
import QRCode from "qrcode";
import { afterEach, describe, expect, it, vi } from "vitest";

import { dataUrlBytes, saveFile, showInFolder } from "@/lib/files/save-file";
import {
  revealArgument,
  safeFileName,
  saveToDownloads,
} from "@/lib/files/save-to-downloads";
import { buildZip, crc32 } from "@/lib/files/zip";
import { desktopBuildProblem } from "@/lib/floor/public-site";
import { tableOrderUrl, tableQrPng } from "@/lib/floor/table-qr";

afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
});

describe("saving into Downloads", () => {
  it("keeps plain export names and refuses anything else", () => {
    expect(safeFileName("Annamithra-T1-QR.png")).toBe("Annamithra-T1-QR.png");
    expect(safeFileName("menu.CSV")).toBe("menu.csv");
    expect(safeFileName("..\\..\\evil.png")).toBe(null);
    expect(safeFileName("a/b:c.zip")).toBe("a-b-c.zip");
    for (const bad of [
      "run.exe",
      "run.png.bat",
      "run.lnk",
      ".png",
      "nul.csv",
      "",
      `${"x".repeat(130)}.csv`,
    ]) {
      expect(safeFileName(bad), bad).toBeNull();
    }
  });

  it("never replaces an existing file", async () => {
    const dir = await mkdtemp(path.join(tmpdir(), "pos-dl-"));
    try {
      const bytes = (text: string) => new TextEncoder().encode(text);
      expect(await saveToDownloads("menu.csv", bytes("one"), dir)).toBe(
        "menu.csv",
      );
      expect(await saveToDownloads("menu.csv", bytes("two"), dir)).toBe(
        "menu (2).csv",
      );
      expect(await readFile(path.join(dir, "menu.csv"), "utf8")).toBe("one");
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  it("shows only a file that is in Downloads", async () => {
    const dir = await mkdtemp(path.join(tmpdir(), "pos dl-"));
    try {
      await saveToDownloads("T1 (2).png", new Uint8Array([1]), dir);
      expect(await revealArgument("T1 (2).png", dir)).toBe(
        `/select,"${path.join(dir, "T1 (2).png")}"`,
      );
      for (const bad of [
        "missing.png",
        "..\\T1 (2).png",
        "../T1 (2).png",
        'T1 (2).png" /root,"C:\\',
        "run.exe",
        "",
      ]) {
        expect(await revealArgument(bad, dir), bad).toBeNull();
      }
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  it("offers to show a file only where the till saved it", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => Response.json({ name: "T1.png" })),
    );
    const saved = await saveFile(new Blob(["x"]), "T1.png", true);
    expect(saved.savedName).toBe("T1.png");
    expect(await showInFolder("T1.png")).toBeNull();
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => Response.json({ error: "Gone." }, { status: 404 })),
    );
    expect(await showInFolder("T1.png")).toBe("Gone.");
  });

  it("tells the user where the file went, or why it was not saved", async () => {
    const answer = (status: number, body: unknown) =>
      vi.stubGlobal(
        "fetch",
        vi.fn(async () => Response.json(body, { status })),
      );
    answer(200, { name: "T1 (2).png" });
    expect(await saveFile(new Blob(["x"]), "T1.png", true)).toEqual({
      error: null,
      message: "Saved T1 (2).png to Downloads.",
      savedName: "T1 (2).png",
    });
    answer(507, { error: "The disk is full." });
    expect(await saveFile(new Blob(["x"]), "T1.png", true)).toEqual({
      error: "The disk is full.",
      message: null,
    });
  });
});

describe("zip", () => {
  it("has the standard CRC and one entry per file", () => {
    expect(crc32(new TextEncoder().encode("123456789"))).toBe(0xcbf43926);
    const one = new TextEncoder().encode("first");
    const zip = Buffer.from(
      buildZip([
        { name: "T1.png", bytes: one },
        { name: "t1.png", bytes: one },
      ]),
    );
    expect(zip.readUInt32LE(0)).toBe(0x04034b50);
    const end = zip.length - 22;
    expect(zip.readUInt32LE(end)).toBe(0x06054b50);
    expect(zip.readUInt16LE(end + 10)).toBe(2);
    expect(zip.readUInt32LE(zip.readUInt32LE(end + 16))).toBe(0x02014b50);
    expect(zip.includes("t1 (2).png")).toBe(true);
  });
});

describe("table QR code", () => {
  it("encodes the public menu address in the downloaded image", async () => {
    vi.stubEnv("NEXT_PUBLIC_APP_URL", "https://menu.example.test/");
    const link = tableOrderUrl("token-1", "http://127.0.0.1:47613");
    expect(link).toEqual({
      url: "https://menu.example.test/t/token-1",
      forPrint: true,
    });
    const image = await loadImage(
      Buffer.from(dataUrlBytes(await tableQrPng(link.url))),
    );
    const canvas = createCanvas(image.width, image.height);
    const context = canvas.getContext("2d");
    context.drawImage(image, 0, 0);
    // Read the modules back from the pixels and compare with a fresh code.
    const { modules } = QRCode.create(link.url, { errorCorrectionLevel: "M" });
    const cell = image.width / (modules.size + 4);
    for (let row = 0; row < modules.size; row += 1) {
      for (let column = 0; column < modules.size; column += 1) {
        const [red] = context.getImageData(
          Math.floor((column + 2.5) * cell),
          Math.floor((row + 2.5) * cell),
          1,
          1,
        ).data;
        if (red < 128 !== Boolean(modules.get(row, column))) {
          throw new Error(`module ${row},${column} differs`);
        }
      }
    }
  });

  it("stops a desktop build that has no public menu address", () => {
    for (const url of [undefined, "", "http://127.0.0.1:47613", "menu.test"]) {
      expect(
        desktopBuildProblem({ DESKTOP_BUILD: "1", NEXT_PUBLIC_APP_URL: url }),
      ).toContain("NEXT_PUBLIC_APP_URL");
    }
    expect(
      desktopBuildProblem({
        DESKTOP_BUILD: "1",
        NEXT_PUBLIC_APP_URL: "https://menu.example.test",
      }),
    ).toBeNull();
    // The web build uses its own address.
    expect(desktopBuildProblem({})).toBeNull();
  });

  it("is not printable when it points at this computer", () => {
    for (const local of [
      "http://localhost:3000",
      "http://127.0.0.1:47613",
      "http://[::1]:3000",
      "",
    ]) {
      vi.stubEnv("NEXT_PUBLIC_APP_URL", local);
      expect(tableOrderUrl("t", "http://127.0.0.1:47613").forPrint).toBe(false);
    }
  });
});
