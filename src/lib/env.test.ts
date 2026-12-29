import { describe, expect, it } from "vitest";

import { fillUnsetEnv } from "@/lib/env-file";
import { parsePublicEnv } from "@/lib/env";

const validPublic = {
  NEXT_PUBLIC_SUPABASE_URL: "https://example.supabase.co",
  NEXT_PUBLIC_SUPABASE_ANON_KEY: "example-anon-key",
};

describe("parsePublicEnv", () => {
  it("returns the public variables", () => {
    expect(parsePublicEnv(validPublic)).toEqual(validPublic);
  });

  it("throws when a public variable is missing", () => {
    expect(() => parsePublicEnv({})).toThrow(/NEXT_PUBLIC_SUPABASE_URL/);
  });

  it("throws when a public variable is empty", () => {
    expect(() =>
      parsePublicEnv({
        ...validPublic,
        NEXT_PUBLIC_SUPABASE_ANON_KEY: "",
      }),
    ).toThrow(/NEXT_PUBLIC_SUPABASE_ANON_KEY/);
  });
});

describe("fillUnsetEnv", () => {
  it("fills only keys that are unset", () => {
    const target: Record<string, string | undefined> = {
      NEON_DATA_API_URL: "https://real.example.test/rest/v1",
    };

    fillUnsetEnv(
      target,
      [
        "# comment",
        "NEON_DATA_API_URL=https://placeholder.example.test/rest/v1",
        "NEON_REALTIME_SECRET=replace_me",
        "",
      ].join("\n"),
    );

    expect(target.NEON_DATA_API_URL).toBe("https://real.example.test/rest/v1");
    expect(target.NEON_REALTIME_SECRET).toBe("replace_me");
  });

  it("resolves a $NAME value from the environment, then from the example", () => {
    const target: Record<string, string | undefined> = {
      NEON_DATA_API_URL: "https://real.example.test/rest/v1",
    };

    fillUnsetEnv(
      target,
      [
        "NEON_DATA_API_URL=https://placeholder.example.test/rest/v1",
        "NEON_REALTIME_URL=wss://placeholder.example.test",
        "NEXT_PUBLIC_NEON_DATA_API_URL=$NEON_DATA_API_URL",
        "NEXT_PUBLIC_NEON_REALTIME_URL=$NEON_REALTIME_URL",
      ].join("\n"),
    );

    expect(target.NEXT_PUBLIC_NEON_DATA_API_URL).toBe(
      "https://real.example.test/rest/v1",
    );
    expect(target.NEXT_PUBLIC_NEON_REALTIME_URL).toBe(
      "wss://placeholder.example.test",
    );
  });
});
