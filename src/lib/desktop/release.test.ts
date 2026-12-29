import { readFileSync } from "node:fs";
import { resolve } from "node:path";

import { describe, expect, it } from "vitest";

import {
  bumpVersion,
  cargoVersion,
  compareVersions,
  looksLikeUpdaterPubkey,
  manualInstallNote,
  parseReleaseMessage,
  patchManifest,
  releaseConfig,
  releaseMessage,
  requiredSchemaFrom,
  setCargoLockVersion,
  setCargoVersion,
  updaterEndpoint,
  versionProblems,
} from "../../../scripts/desktop/release-lib.mjs";
import { REQUIRED_SCHEMA } from "@/lib/schema-version";

const root = resolve(__dirname, "../../..");
const read = (file: string) => readFileSync(resolve(root, file), "utf8");
const testPubkey = read("src-tauri/tests/fixtures/updater/test.key.pub").trim();

describe("versions", () => {
  it("compares numerically, not as text", () => {
    expect(compareVersions("0.10.0", "0.9.9")).toBeGreaterThan(0);
    expect(compareVersions("1.0.0", "1.0.0")).toBe(0);
    expect(compareVersions("0.5.2", "0.6.0")).toBeLessThan(0);
    expect(() => compareVersions("0.6", "0.6.0")).toThrow();
  });

  it("bumps patch, minor and major", () => {
    expect(bumpVersion("0.5.2", "patch")).toBe("0.5.3");
    expect(bumpVersion("0.5.2", "minor")).toBe("0.6.0");
    expect(bumpVersion("0.5.2", "major")).toBe("1.0.0");
    expect(() => bumpVersion("0.5.2", "beta")).toThrow();
  });

  it("reads and sets only the [package] version in Cargo.toml", () => {
    const toml = read("src-tauri/Cargo.toml");
    expect(cargoVersion(toml)).toBe(JSON.parse(read("package.json")).version);
    const bumped = setCargoVersion(toml, "9.8.7");
    expect(cargoVersion(bumped)).toBe("9.8.7");
    // Dependency versions are untouched.
    expect(bumped).toContain('tauri = { version = "2"');
  });

  it("sets only this crate in Cargo.lock", () => {
    const lock = read("src-tauri/Cargo.lock");
    const bumped = setCargoLockVersion(lock, "annamithra-pos", "9.8.7");
    expect(bumped).toMatch(/name = "annamithra-pos"\r?\nversion = "9\.8\.7"/);
    expect(bumped.split("\n").length).toBe(lock.split("\n").length);
    expect(() => setCargoLockVersion(lock, "no-such-crate", "1.0.0")).toThrow();
  });

  it("the repository's three versions agree today", () => {
    const version = JSON.parse(read("package.json")).version as string;
    expect(
      versionProblems(`v${version}`, {
        packageJson: version,
        cargoToml: cargoVersion(read("src-tauri/Cargo.toml")),
        tauriConf: JSON.parse(read("src-tauri/tauri.conf.json")).version,
      }),
    ).toEqual([]);
  });

  it("refuses a tag that differs from any file, or is not vX.Y.Z", () => {
    const same = {
      packageJson: "0.6.0",
      cargoToml: "0.6.0",
      tauriConf: "0.6.0",
    };
    expect(versionProblems("v0.6.0", same)).toEqual([]);
    expect(versionProblems("v0.6.1", same)).toHaveLength(3);
    expect(versionProblems("v0.6.0", { ...same, cargoToml: "0.5.2" })).toEqual([
      "src-tauri/Cargo.toml is 0.5.2, the tag is v0.6.0.",
    ]);
    expect(versionProblems("pre-auto-update", same)[0]).toMatch(/not vMAJOR/);
    expect(versionProblems("v0.6", same)[0]).toMatch(/not vMAJOR/);
  });
});

describe("release config", () => {
  const template = JSON.parse(read("src-tauri/tauri.release.conf.json"));

  it("commits no public key and turns on signed versions and passive installs", () => {
    expect(template.plugins.updater.pubkey).toBe("");
    expect(template.plugins.updater.requireSignedVersion).toBe(true);
    expect(template.plugins.updater.windows.installMode).toBe("passive");
    expect(template.bundle.createUpdaterArtifacts).toBe(true);
  });

  it("keeps the base config free of the updater (local builds need no key)", () => {
    const base = JSON.parse(read("src-tauri/tauri.conf.json"));
    expect(base.plugins?.updater).toBeUndefined();
    expect(base.bundle.createUpdaterArtifacts).toBeUndefined();
    expect(base.bundle.windows.nsis.installMode).toBe("currentUser");
  });

  it("fills the key and the releases repo endpoint", () => {
    const { config, problems } = releaseConfig(template, {
      TAURI_UPDATER_PUBKEY: testPubkey,
      RELEASES_REPO: "Tharun007-TK/annamithra-pos-releases",
    });
    expect(problems).toEqual([]);
    expect(config).toMatchObject({
      plugins: {
        updater: {
          pubkey: testPubkey,
          endpoints: [
            "https://github.com/Tharun007-TK/annamithra-pos-releases/releases/latest/download/latest.json",
          ],
        },
      },
    });
  });

  it("lets UPDATER_ENDPOINT point at other storage, https only", () => {
    expect(
      updaterEndpoint({
        UPDATER_ENDPOINT: "https://example.com/pos/latest.json",
      }),
    ).toBe("https://example.com/pos/latest.json");
    const { problems } = releaseConfig(template, {
      TAURI_UPDATER_PUBKEY: testPubkey,
      UPDATER_ENDPOINT: "http://example.com/latest.json",
    });
    expect(problems).toEqual(["The updater endpoint must use https://."]);
  });

  it("stops without a key, with a wrong key or without a repo", () => {
    expect(releaseConfig(template, {}).problems).toHaveLength(2);
    expect(
      releaseConfig(template, {
        TAURI_UPDATER_PUBKEY: "not-a-key",
        RELEASES_REPO: "a/b",
      }).problems,
    ).toEqual([
      "TAURI_UPDATER_PUBKEY is not a Tauri updater public key (the contents of the .key.pub file).",
    ]);
    expect(looksLikeUpdaterPubkey(testPubkey)).toBe(true);
  });
});

describe("release notes", () => {
  it("round-trips notes and the mandatory flag through the tag message", () => {
    expect(
      parseReleaseMessage(releaseMessage("Faster printing.", true)),
    ).toEqual({
      notes: "Faster printing.",
      mandatory: true,
    });
    expect(
      parseReleaseMessage(releaseMessage("Fixes.\n\n- one\n- two", false)),
    ).toEqual({
      notes: "Fixes.\n\n- one\n- two",
      mandatory: false,
    });
  });

  it("requires notes", () => {
    expect(() => releaseMessage("  ", false)).toThrow(/notes are required/);
  });

  it("tells old tills to install the first updater build by hand", () => {
    expect(manualInstallNote("0.6.0")).toMatch(
      /install this version once by hand/,
    );
    expect(manualInstallNote("0.6.1")).toBeNull();
  });
});

describe("latest.json", () => {
  const manifest = {
    version: "0.6.0",
    notes: "x",
    platforms: {
      "windows-x86_64": {
        url: "https://github.com/o/r/releases/download/v0.6.0/Annamithra.POS_0.6.0_x64-setup.exe",
        signature: "sig",
      },
    },
  };

  it("adds this build's REQUIRED_SCHEMA and the mandatory flag", () => {
    const schema = requiredSchemaFrom(read("src/lib/schema-version.ts"));
    expect(schema).toBe(REQUIRED_SCHEMA);
    expect(
      patchManifest(manifest, {
        tag: "v0.6.0",
        repo: "o/r",
        requiredSchema: schema,
        mandatory: false,
      }),
    ).toMatchObject({
      requiredSchema: schema,
      mandatory: false,
      version: "0.6.0",
    });
  });

  it("refuses a manifest for another version, repo or without a signed Windows entry", () => {
    const release = {
      tag: "v0.6.0",
      repo: "o/r",
      requiredSchema: 1,
      mandatory: false,
    };
    expect(() =>
      patchManifest({ ...manifest, version: "0.5.2" }, release),
    ).toThrow(/is for 0.5.2/);
    expect(() =>
      patchManifest(manifest, { ...release, repo: "o/private" }),
    ).toThrow(/points at/);
    expect(() =>
      patchManifest({ ...manifest, platforms: {} }, release),
    ).toThrow(/windows-x86_64/);
  });
});
