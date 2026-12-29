import { afterEach, describe, expect, it } from "vitest";

import {
  qrDownloadName,
  tableOrderPath,
  tableOrderUrl,
} from "@/lib/floor/table-qr";

describe("table QR links", () => {
  const previous = process.env.NEXT_PUBLIC_APP_URL;

  afterEach(() => {
    if (previous === undefined) {
      delete process.env.NEXT_PUBLIC_APP_URL;
    } else {
      process.env.NEXT_PUBLIC_APP_URL = previous;
    }
  });

  it("keeps the token in the path and not the table name", () => {
    expect(tableOrderPath("harbour-table-3")).toBe("/t/harbour-table-3");
  });

  it("uses the public app URL when it is set", () => {
    process.env.NEXT_PUBLIC_APP_URL = "https://annamithra.vercel.app/";
    expect(tableOrderUrl("abc")).toEqual({
      url: "https://annamithra.vercel.app/t/abc",
      forPrint: true,
    });
  });

  it("falls back to the page origin and marks the code not for print", () => {
    delete process.env.NEXT_PUBLIC_APP_URL;
    expect(tableOrderUrl("abc", "http://localhost:3000")).toEqual({
      url: "http://localhost:3000/t/abc",
      forPrint: false,
    });
  });

  it("names the file from the restaurant and the table code", () => {
    expect(qrDownloadName("Annamithra", "T1")).toBe("Annamithra-T1-QR.png");
    expect(qrDownloadName("Annamithra", "t2")).toBe("Annamithra-t2-QR.png");
    // Two rooms can each have a table 1.
    expect(qrDownloadName("Annamithra", "1", "Yard (Non-AC)")).toBe(
      "Annamithra-1-Yard-Non-AC-QR.png",
    );
  });
});
