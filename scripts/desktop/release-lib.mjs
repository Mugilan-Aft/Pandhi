/**
 * Pure helpers for desktop releases (docs/desktop-updates.md), shared by
 * scripts/release.mjs, the release workflow and src/lib/desktop/release.test.ts.
 * No I/O here.
 */

/** Build-time public settings a release build must have. */
export const REQUIRED_PUBLIC_VARS = [
  "NEXT_PUBLIC_APP_URL",
  "NEXT_PUBLIC_NEON_DATA_API_URL",
  "NEXT_PUBLIC_NEON_REALTIME_URL",
  "NEXT_PUBLIC_NEON_STORAGE_URL",
];

/** Server secrets that must never be present in a release build. */
export const FORBIDDEN_BUILD_VARS = [
  "DATABASE_URL",
  "DATABASE_URL_UNPOOLED",
  "NEON_AUTH_COOKIE_SECRET",
  "NEON_AUTH_ADMIN_EMAIL",
  "NEON_AUTH_ADMIN_PASSWORD",
  "NEON_REALTIME_SECRET",
  "AWS_ACCESS_KEY_ID",
  "AWS_SECRET_ACCESS_KEY",
];

/** The first version that carries the updater. */
export const FIRST_UPDATER_VERSION = "0.6.0";

const SEMVER = /^(\d+)\.(\d+)\.(\d+)$/;
const TAG = /^v(\d+)\.(\d+)\.(\d+)$/;

/**
 * @param {string} version
 * @returns {[number, number, number] | null}
 */
export function parseVersion(version) {
  const match = SEMVER.exec(version.trim());
  return match ? [Number(match[1]), Number(match[2]), Number(match[3])] : null;
}

/**
 * Negative when a < b, 0 when equal, positive when a > b.
 * @param {string} a
 * @param {string} b
 * @returns {number}
 */
export function compareVersions(a, b) {
  const left = parseVersion(a);
  const right = parseVersion(b);
  if (!left || !right) {
    throw new Error(`Not a version: ${left ? b : a}`);
  }
  for (let i = 0; i < 3; i += 1) {
    if (left[i] !== right[i]) {
      return left[i] - right[i];
    }
  }
  return 0;
}

/**
 * @param {string} version
 * @param {string} kind patch | minor | major
 * @returns {string}
 */
export function bumpVersion(version, kind) {
  const parts = parseVersion(version);
  if (!parts) {
    throw new Error(`Not a version: ${version}`);
  }
  const [major, minor, patch] = parts;
  if (kind === "patch") return `${major}.${minor}.${patch + 1}`;
  if (kind === "minor") return `${major}.${minor + 1}.0`;
  if (kind === "major") return `${major + 1}.0.0`;
  throw new Error(`Use patch, minor or major, not "${kind}".`);
}

/**
 * The version in Cargo.toml's [package] section.
 * @param {string} text
 * @returns {string | null}
 */
export function cargoVersion(text) {
  const section = /^\[package\]\s*$([\s\S]*?)(?=^\[|(?![\s\S]))/m.exec(text);
  const version = section ? /^version\s*=\s*"([^"]+)"/m.exec(section[1]) : null;
  return version ? version[1] : null;
}

/**
 * @param {string} text Cargo.toml
 * @param {string} version
 * @returns {string}
 */
export function setCargoVersion(text, version) {
  const current = cargoVersion(text);
  if (!current) {
    throw new Error("Cargo.toml has no [package] version.");
  }
  return text.replace(
    /(^\[package\]\s*$[\s\S]*?^version\s*=\s*")[^"]+(")/m,
    `$1${version}$2`,
  );
}

/**
 * Sets one package's version in Cargo.lock.
 * @param {string} text Cargo.lock
 * @param {string} name
 * @param {string} version
 * @returns {string}
 */
export function setCargoLockVersion(text, name, version) {
  const pattern = new RegExp(
    `(\\[\\[package\\]\\]\\r?\\nname = "${name.replace(/[-]/g, "\\-")}"\\r?\\nversion = ")[^"]+(")`,
  );
  if (!pattern.test(text)) {
    throw new Error(`Cargo.lock has no package ${name}.`);
  }
  return text.replace(pattern, `$1${version}$2`);
}

/**
 * Problems that stop a release: the tag and the three versions must agree.
 * @param {string} tag e.g. v0.6.0
 * @param {{ packageJson: string | null, cargoToml: string | null, tauriConf: string | null }} versions
 * @returns {string[]}
 */
export function versionProblems(tag, versions) {
  const problems = [];
  const match = TAG.exec(tag);
  if (!match) {
    problems.push(`Tag "${tag}" is not vMAJOR.MINOR.PATCH.`);
  }
  const want = match ? tag.slice(1) : null;
  /** @type {[string, string | null][]} */
  const entries = [
    ["package.json", versions.packageJson],
    ["src-tauri/Cargo.toml", versions.cargoToml],
    ["src-tauri/tauri.conf.json", versions.tauriConf],
  ];
  for (const [file, version] of entries) {
    if (!version) {
      problems.push(`${file} has no version.`);
    } else if (want && version !== want) {
      problems.push(`${file} is ${version}, the tag is ${tag}.`);
    }
  }
  return problems;
}

/**
 * Names in `names` that are unset or blank in `env`.
 * @param {Record<string, string | undefined>} env
 * @param {string[]} names
 * @returns {string[]}
 */
export function missingVars(env, names) {
  return names.filter((name) => !env[name]?.trim());
}

/**
 * The updater endpoint: UPDATER_ENDPOINT, else the releases repo's latest.json.
 * @param {Record<string, string | undefined>} env
 * @returns {string | null}
 */
export function updaterEndpoint(env) {
  const explicit = env.UPDATER_ENDPOINT?.trim();
  if (explicit) {
    return explicit;
  }
  const repo = env.RELEASES_REPO?.trim();
  return repo && /^[\w.-]+\/[\w.-]+$/.test(repo)
    ? `https://github.com/${repo}/releases/latest/download/latest.json`
    : null;
}

/**
 * A minisign public key as `tauri signer generate` writes it: base64 of
 * "untrusted comment: …\n<key>".
 * @param {string} key
 * @returns {boolean}
 */
export function looksLikeUpdaterPubkey(key) {
  try {
    const text = Buffer.from(key.trim(), "base64").toString("utf8");
    return /^untrusted comment: .*\n[A-Za-z0-9+/=]{40,}\s*$/.test(text);
  } catch {
    return false;
  }
}

/**
 * The release build's config overlay: the committed template plus the
 * public key and endpoint.
 * @param {{ bundle?: Record<string, unknown>, plugins: { updater: Record<string, unknown> } }} template
 * @param {Record<string, string | undefined>} env
 * @returns {{ config: unknown, problems: string[] }}
 */
export function releaseConfig(template, env) {
  const problems = [];
  const pubkey = env.TAURI_UPDATER_PUBKEY?.trim() ?? "";
  if (!pubkey) {
    problems.push("TAURI_UPDATER_PUBKEY is not set.");
  } else if (!looksLikeUpdaterPubkey(pubkey)) {
    problems.push(
      "TAURI_UPDATER_PUBKEY is not a Tauri updater public key (the contents of the .key.pub file).",
    );
  }
  const endpoint = updaterEndpoint(env);
  if (!endpoint) {
    problems.push("Set RELEASES_REPO (owner/name) or UPDATER_ENDPOINT.");
  } else if (!endpoint.startsWith("https://")) {
    problems.push("The updater endpoint must use https://.");
  }
  const config = {
    ...template,
    plugins: {
      ...template.plugins,
      updater: {
        ...template.plugins.updater,
        pubkey,
        endpoints: endpoint ? [endpoint] : [],
      },
    },
  };
  return { config, problems };
}

/**
 * Notes and flags from an annotated tag's message. A line
 * "Mandatory: yes" marks a release every till must take; it is not shown.
 * @param {string} message
 * @returns {{ notes: string, mandatory: boolean }}
 */
export function parseReleaseMessage(message) {
  let mandatory = false;
  const kept = [];
  for (const line of message.replace(/\r\n/g, "\n").split("\n")) {
    if (/^mandatory:\s*yes\s*$/i.test(line.trim())) {
      mandatory = true;
    } else if (!/^-----BEGIN PGP SIGNATURE-----/.test(line)) {
      kept.push(line);
    } else {
      break;
    }
  }
  return { notes: kept.join("\n").trim(), mandatory };
}

/**
 * The tag message `pnpm release` writes.
 * @param {string} notes
 * @param {boolean} mandatory
 * @returns {string}
 */
export function releaseMessage(notes, mandatory) {
  const text = notes.trim();
  if (!text) {
    throw new Error("Release notes are required (--notes or --notes-file).");
  }
  return mandatory ? `${text}\n\nMandatory: yes\n` : `${text}\n`;
}

/**
 * The note every release up to and including the first updater build
 * carries: older tills cannot find it by themselves.
 * @param {string} version
 * @returns {string | null}
 */
export function manualInstallNote(version) {
  return compareVersions(version, FIRST_UPDATER_VERSION) <= 0
    ? `Tills on 0.5.2 or older have no updater: install this version once by hand on every till (close the app, run the setup .exe, keep the defaults). Settings, sign-in and open carts are kept. Later versions arrive in the app.`
    : null;
}

/**
 * REQUIRED_SCHEMA from src/lib/schema-version.ts.
 * @param {string} source
 * @returns {number}
 */
export function requiredSchemaFrom(source) {
  const match = /export const REQUIRED_SCHEMA = (\d+);/.exec(source);
  if (!match) {
    throw new Error(
      "REQUIRED_SCHEMA was not found in src/lib/schema-version.ts.",
    );
  }
  return Number(match[1]);
}

/**
 * Adds requiredSchema and mandatory to tauri-action's latest.json, after
 * checking it describes this release from this repository.
 * @param {Record<string, unknown>} manifest
 * @param {{ tag: string, repo: string, requiredSchema: number, mandatory: boolean }} release
 * @returns {Record<string, unknown>}
 */
export function patchManifest(manifest, release) {
  const version = String(manifest.version ?? "").replace(/^v/, "");
  if (`v${version}` !== release.tag) {
    throw new Error(
      `latest.json is for ${version}, the tag is ${release.tag}.`,
    );
  }
  const platforms =
    /** @type {Record<string, { url?: string, signature?: string }>} */ (
      manifest.platforms ?? {}
    );
  const windows = platforms["windows-x86_64"];
  if (!windows?.url || !windows.signature) {
    throw new Error("latest.json has no signed windows-x86_64 entry.");
  }
  const expected = `https://github.com/${release.repo}/releases/download/${release.tag}/`;
  for (const [target, entry] of Object.entries(platforms)) {
    if (!entry.url?.startsWith(expected)) {
      throw new Error(
        `latest.json ${target} points at ${entry.url}, not ${expected}…`,
      );
    }
  }
  if (!Number.isInteger(release.requiredSchema) || release.requiredSchema < 0) {
    throw new Error("requiredSchema must be a whole number.");
  }
  return {
    ...manifest,
    requiredSchema: release.requiredSchema,
    mandatory: release.mandatory,
  };
}
