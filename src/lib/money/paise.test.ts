import { expect, it } from "vitest";

import { asPaise } from "@/lib/money/paise";

it("brands an integer paise value without changing it", () => {
  expect(asPaise(1250n)).toBe(1250n);
});
