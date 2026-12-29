//! Reads and checks the till's settings file (dotenv format).
//!
//! Nothing here returns or logs a value: problems name the key only, so the
//! message is safe to show on screen and to write to desktop-error.log.

use std::collections::BTreeMap;
use std::fmt;

/// Keys the bundled server cannot start without. This mirrors
/// `serverEnvSchema` in src/lib/env.server.ts, which src/instrumentation.ts
/// parses at boot; src/lib/env.server.test.ts fails if the two drift.
pub const REQUIRED_KEYS: &[&str] = &[
  "DATABASE_URL",
  "NEON_AUTH_BASE_URL",
  "NEON_AUTH_COOKIE_SECRET",
  "NEON_REALTIME_SECRET",
  "AWS_ACCESS_KEY_ID",
  "AWS_SECRET_ACCESS_KEY",
  "AWS_ENDPOINT_URL_S3",
  "AWS_REGION",
  "NEXT_PUBLIC_NEON_DATA_API_URL",
  "NEXT_PUBLIC_NEON_REALTIME_URL",
  "NEXT_PUBLIC_NEON_STORAGE_URL",
];

/// Required keys the server parses as URLs (`z.url()`).
const URL_KEYS: &[&str] = &[
  "NEON_AUTH_BASE_URL",
  "AWS_ENDPOINT_URL_S3",
  "NEXT_PUBLIC_NEON_DATA_API_URL",
  "NEXT_PUBLIC_NEON_REALTIME_URL",
  "NEXT_PUBLIC_NEON_STORAGE_URL",
];

pub const COOKIE_SECRET_KEY: &str = "NEON_AUTH_COOKIE_SECRET";
pub const COOKIE_SECRET_MIN_CHARS: usize = 32;

/// The mark every value in .env.example carries.
const PLACEHOLDER_MARK: &str = "replace_me";

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum ProblemKind {
  Missing,
  Placeholder,
  TooShort,
  NotUrl,
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct EnvProblem {
  pub kind: ProblemKind,
  pub key: String,
}

/// Decodes a settings file: UTF-8 (BOM optional) or UTF-16 with a BOM, which
/// is what Windows Notepad writes for "Unicode".
pub fn decode_text(bytes: &[u8]) -> String {
  let utf16 = |pairs: std::slice::ChunksExact<'_, u8>, little: bool| -> String {
    let units: Vec<u16> = pairs
      .map(|p| {
        if little {
          u16::from_le_bytes([p[0], p[1]])
        } else {
          u16::from_be_bytes([p[0], p[1]])
        }
      })
      .collect();
    String::from_utf16_lossy(&units)
  };
  match bytes {
    [0xFF, 0xFE, rest @ ..] => utf16(rest.chunks_exact(2), true),
    [0xFE, 0xFF, rest @ ..] => utf16(rest.chunks_exact(2), false),
    _ => String::from_utf8_lossy(bytes).into_owned(),
  }
}

/// Parses dotenv text into key/value pairs.
///
/// Handles a UTF-8 BOM, CRLF line ends, `export KEY=value`, single and double
/// quotes, and ` # comment` after an unquoted value. A value that is exactly
/// `$OTHER` or `${OTHER}` takes OTHER's value (one level, as Next.js does for
/// the NEXT_PUBLIC_* aliases); single-quoted values are never expanded.
pub fn parse_dotenv(raw: &str) -> BTreeMap<String, String> {
  let raw = raw.strip_prefix('\u{feff}').unwrap_or(raw);
  let mut values: BTreeMap<String, String> = BTreeMap::new();
  let mut expandable: Vec<String> = Vec::new();

  for line in raw.split('\n') {
    let line = line.trim_end_matches('\r').trim();
    if line.is_empty() || line.starts_with('#') {
      continue;
    }
    let line = line
      .strip_prefix("export")
      .filter(|rest| rest.starts_with([' ', '\t']))
      .map_or(line, str::trim_start);
    let Some((key, rest)) = line.split_once('=') else {
      continue;
    };
    let key = key.trim();
    if !is_key(key) {
      continue;
    }
    let (value, single_quoted) = parse_value(rest.trim());
    if single_quoted {
      expandable.retain(|k| k != key);
    } else if !expandable.iter().any(|k| k == key) {
      expandable.push(key.to_string());
    }
    values.insert(key.to_string(), value);
  }

  let original = values.clone();
  for key in expandable {
    let Some(value) = original.get(&key) else {
      continue;
    };
    if let Some(name) = alias_target(value) {
      if let Some(resolved) = original.get(name) {
        values.insert(key, resolved.clone());
      }
    }
  }
  values
}

fn is_key(key: &str) -> bool {
  let mut chars = key.chars();
  matches!(chars.next(), Some(c) if c.is_ascii_alphabetic() || c == '_')
    && chars.all(|c| c.is_ascii_alphanumeric() || c == '_')
}

/// Returns the value and whether it was single-quoted.
fn parse_value(rest: &str) -> (String, bool) {
  for quote in ['"', '\''] {
    if let Some(inner) = rest.strip_prefix(quote) {
      if let Some(end) = inner.find(quote) {
        // Anything after the closing quote (a comment) is dropped.
        return (inner[..end].to_string(), quote == '\'');
      }
    }
  }
  // Unquoted: a `#` starts a comment only at the start or after whitespace,
  // so values such as `abc#def` keep their `#`.
  let mut end = rest.len();
  let bytes = rest.as_bytes();
  for (i, b) in bytes.iter().enumerate() {
    if *b == b'#' && (i == 0 || bytes[i - 1] == b' ' || bytes[i - 1] == b'\t') {
      end = i;
      break;
    }
  }
  (rest[..end].trim_end().to_string(), false)
}

/// `$NAME` or `${NAME}` as the whole value.
fn alias_target(value: &str) -> Option<&str> {
  let rest = value.strip_prefix('$')?;
  let name = rest
    .strip_prefix('{')
    .and_then(|inner| inner.strip_suffix('}'))
    .unwrap_or(rest);
  is_key(name).then_some(name)
}

/// Checks the parsed settings. Problems name keys only, never values.
pub fn validate_env(vars: &BTreeMap<String, String>) -> Result<(), Vec<EnvProblem>> {
  let mut problems: Vec<EnvProblem> = Vec::new();
  let mut push = |kind: ProblemKind, key: &str| {
    problems.push(EnvProblem {
      kind,
      key: key.to_string(),
    })
  };

  for key in REQUIRED_KEYS {
    let value = vars.get(*key).map(|v| v.trim()).unwrap_or("");
    // An alias whose target is absent stays as `$NAME`: the key is unset.
    if value.is_empty() || alias_target(value).is_some() {
      push(ProblemKind::Missing, key);
      continue;
    }
    if URL_KEYS.contains(key) && !looks_like_url(value) {
      push(ProblemKind::NotUrl, key);
    }
  }

  for (key, value) in vars {
    if value.to_ascii_lowercase().contains(PLACEHOLDER_MARK) {
      push(ProblemKind::Placeholder, key);
    }
  }

  if let Some(secret) = vars.get(COOKIE_SECRET_KEY) {
    let secret = secret.trim();
    let placeholder = secret.to_ascii_lowercase().contains(PLACEHOLDER_MARK);
    if !secret.is_empty() && !placeholder && secret.chars().count() < COOKIE_SECRET_MIN_CHARS {
      push(ProblemKind::TooShort, COOKIE_SECRET_KEY);
    }
  }

  if problems.is_empty() {
    Ok(())
  } else {
    problems.sort();
    problems.dedup();
    Err(problems)
  }
}

fn looks_like_url(value: &str) -> bool {
  ["https://", "http://", "wss://", "ws://"]
    .iter()
    .any(|scheme| value.len() > scheme.len() && value.to_ascii_lowercase().starts_with(scheme))
}

/// A readable summary for the setup screen and desktop-error.log.
pub struct ProblemList<'a>(pub &'a [EnvProblem]);

impl fmt::Display for ProblemList<'_> {
  fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
    let groups = [
      (ProblemKind::Missing, "Missing".to_string()),
      (
        ProblemKind::Placeholder,
        "Still the .env.example placeholder".to_string(),
      ),
      (
        ProblemKind::TooShort,
        format!("Too short (needs {COOKIE_SECRET_MIN_CHARS}+ characters)"),
      ),
      (
        ProblemKind::NotUrl,
        "Not a URL (must start with https://)".to_string(),
      ),
    ];
    let mut first = true;
    for (kind, label) in groups {
      let keys: Vec<&str> = self
        .0
        .iter()
        .filter(|p| p.kind == kind)
        .map(|p| p.key.as_str())
        .collect();
      if keys.is_empty() {
        continue;
      }
      if !first {
        writeln!(f)?;
      }
      first = false;
      write!(f, "{label}: {}", keys.join(", "))?;
    }
    Ok(())
  }
}

/// Public resolvers the server retries through when the PC's own DNS cannot
/// find the Neon hosts. The settings file can override them, or turn the
/// fallback off with `DNS_FALLBACK_SERVERS=off`.
pub const DEFAULT_DNS_FALLBACK_SERVERS: &str = "1.1.1.1,8.8.8.8,9.9.9.9";
pub const DNS_FALLBACK_KEY: &str = "DNS_FALLBACK_SERVERS";
pub const DNS_LAST_GOOD_KEY: &str = "DNS_LAST_GOOD_FILE";

/// Settings the desktop server gets on top of the file: the DNS fallback
/// (unless the file sets it; blank counts as unset) and where to keep the
/// last-known-good addresses (unless the file sets it).
pub fn sidecar_defaults(
  vars: &BTreeMap<String, String>,
  last_good_file: Option<&std::path::Path>,
) -> Vec<(String, String)> {
  let mut extra = Vec::new();
  let unset = |key: &str| !matches!(vars.get(key), Some(v) if !v.trim().is_empty());
  if unset(DNS_FALLBACK_KEY) {
    extra.push((
      DNS_FALLBACK_KEY.to_string(),
      DEFAULT_DNS_FALLBACK_SERVERS.to_string(),
    ));
  }
  if let Some(path) = last_good_file {
    if unset(DNS_LAST_GOOD_KEY) {
      extra.push((DNS_LAST_GOOD_KEY.to_string(), path.display().to_string()));
    }
  }
  extra
}

#[cfg(test)]
mod tests {
  use super::*;

  fn valid_text() -> String {
    [
      "DATABASE_URL=postgresql://u:pw@ep-x-pooler.example.neon.tech/db?sslmode=require",
      "NEON_AUTH_BASE_URL=https://auth.example.neon.tech/db/auth",
      "NEON_AUTH_COOKIE_SECRET=0123456789abcdef0123456789abcdef",
      "NEON_DATA_API_URL=https://api.example.neon.tech/db/rest/v1",
      "NEON_REALTIME_URL=wss://rt.example.neon.tech",
      "NEON_REALTIME_SECRET=rt-secret",
      "AWS_ACCESS_KEY_ID=key-id",
      "AWS_SECRET_ACCESS_KEY=key-secret",
      "AWS_ENDPOINT_URL_S3=https://storage.example.neon.tech",
      "AWS_REGION=ap-southeast-1",
      "NEXT_PUBLIC_NEON_DATA_API_URL=$NEON_DATA_API_URL",
      "NEXT_PUBLIC_NEON_REALTIME_URL=$NEON_REALTIME_URL",
      "NEXT_PUBLIC_NEON_STORAGE_URL=$AWS_ENDPOINT_URL_S3",
    ]
    .join("\n")
  }

  fn problem(kind: ProblemKind, key: &str) -> EnvProblem {
    EnvProblem {
      kind,
      key: key.into(),
    }
  }

  #[test]
  fn strips_bom_and_crlf() {
    let vars = parse_dotenv("\u{feff}A=1\r\nB=two\r\n");
    assert_eq!(vars.get("A").map(String::as_str), Some("1"));
    assert_eq!(vars.get("B").map(String::as_str), Some("two"));
  }

  #[test]
  fn decodes_utf8_bom_and_utf16() {
    assert_eq!(
      parse_dotenv(&decode_text(b"\xEF\xBB\xBFA=1\r\n")).get("A").map(String::as_str),
      Some("1")
    );
    let mut le = vec![0xFF, 0xFE];
    le.extend("A=1\r\n".encode_utf16().flat_map(u16::to_le_bytes));
    assert_eq!(parse_dotenv(&decode_text(&le)).get("A").map(String::as_str), Some("1"));
    let mut be = vec![0xFE, 0xFF];
    be.extend("B=2\n".encode_utf16().flat_map(u16::to_be_bytes));
    assert_eq!(parse_dotenv(&decode_text(&be)).get("B").map(String::as_str), Some("2"));
  }

  #[test]
  fn accepts_export_prefix() {
    let vars = parse_dotenv("export A=1\nexport\tB=2\nexporter=3\n");
    assert_eq!(vars.get("A").map(String::as_str), Some("1"));
    assert_eq!(vars.get("B").map(String::as_str), Some("2"));
    assert_eq!(vars.get("exporter").map(String::as_str), Some("3"));
  }

  #[test]
  fn strips_inline_comment_on_unquoted_values_only() {
    let vars = parse_dotenv(
      "A=value # note\nB=abc#def\nC=\"keep # this\" # drop\nD='x # y'\nE=  # only comment\n",
    );
    assert_eq!(vars.get("A").map(String::as_str), Some("value"));
    assert_eq!(vars.get("B").map(String::as_str), Some("abc#def"));
    assert_eq!(vars.get("C").map(String::as_str), Some("keep # this"));
    assert_eq!(vars.get("D").map(String::as_str), Some("x # y"));
    assert_eq!(vars.get("E").map(String::as_str), Some(""));
  }

  #[test]
  fn skips_comments_blank_and_bad_lines() {
    let vars = parse_dotenv("# c\n\n  \nnot a pair\n1BAD=x\nGOOD=y\n");
    assert_eq!(vars.len(), 1);
    assert_eq!(vars.get("GOOD").map(String::as_str), Some("y"));
  }

  #[test]
  fn keeps_equals_inside_value() {
    let vars = parse_dotenv("URL=postgres://h/db?a=1&b=2\n");
    assert_eq!(vars.get("URL").map(String::as_str), Some("postgres://h/db?a=1&b=2"));
  }

  #[test]
  fn expands_one_level_aliases() {
    let vars = parse_dotenv("A=real\nB=$A\nC=${A}\nD=$B\nE='$A'\nF=$MISSING\n");
    assert_eq!(vars.get("B").map(String::as_str), Some("real"));
    assert_eq!(vars.get("C").map(String::as_str), Some("real"));
    // One level only: D points at B's raw text.
    assert_eq!(vars.get("D").map(String::as_str), Some("$A"));
    assert_eq!(vars.get("E").map(String::as_str), Some("$A"));
    assert_eq!(vars.get("F").map(String::as_str), Some("$MISSING"));
  }

  #[test]
  fn alias_defined_before_target_still_expands() {
    let vars = parse_dotenv("B=$A\nA=real\n");
    assert_eq!(vars.get("B").map(String::as_str), Some("real"));
  }

  #[test]
  fn accepts_a_complete_file() {
    assert_eq!(validate_env(&parse_dotenv(&valid_text())), Ok(()));
  }

  #[test]
  fn reports_missing_keys_by_name() {
    let text = valid_text().replace("AWS_REGION=ap-southeast-1", "");
    let err = validate_env(&parse_dotenv(&text)).unwrap_err();
    assert_eq!(err, vec![problem(ProblemKind::Missing, "AWS_REGION")]);
  }

  #[test]
  fn unresolved_alias_counts_as_missing() {
    let text = valid_text().replace("NEON_DATA_API_URL=https://api.example.neon.tech/db/rest/v1\n", "");
    let err = validate_env(&parse_dotenv(&text)).unwrap_err();
    assert_eq!(
      err,
      vec![problem(ProblemKind::Missing, "NEXT_PUBLIC_NEON_DATA_API_URL")]
    );
  }

  #[test]
  fn rejects_example_placeholders() {
    let example = include_str!("../../.env.example");
    let err = validate_env(&parse_dotenv(example)).unwrap_err();
    assert!(err.contains(&problem(ProblemKind::Placeholder, "DATABASE_URL")));
    assert!(err.contains(&problem(ProblemKind::Placeholder, COOKIE_SECRET_KEY)));
    assert!(err.contains(&problem(ProblemKind::Placeholder, "NEON_AUTH_ADMIN_PASSWORD")));
    assert!(!err.iter().any(|p| p.kind == ProblemKind::Missing));
  }

  #[test]
  fn requires_long_cookie_secret() {
    let text = valid_text().replace(
      "NEON_AUTH_COOKIE_SECRET=0123456789abcdef0123456789abcdef",
      "NEON_AUTH_COOKIE_SECRET=0123456789abcdef0123456789abcde",
    );
    let err = validate_env(&parse_dotenv(&text)).unwrap_err();
    assert_eq!(err, vec![problem(ProblemKind::TooShort, COOKIE_SECRET_KEY)]);
  }

  #[test]
  fn rejects_non_url_values() {
    let text = valid_text().replace(
      "NEON_AUTH_BASE_URL=https://auth.example.neon.tech/db/auth",
      "NEON_AUTH_BASE_URL=auth.example.neon.tech",
    );
    let err = validate_env(&parse_dotenv(&text)).unwrap_err();
    assert_eq!(err, vec![problem(ProblemKind::NotUrl, "NEON_AUTH_BASE_URL")]);
  }

  #[test]
  fn message_names_keys_never_values() {
    let text = format!(
      "{}\nNEON_AUTH_ADMIN_PASSWORD=replace_me_secret_value",
      valid_text().replace("AWS_REGION=ap-southeast-1", "")
    );
    let err = validate_env(&parse_dotenv(&text)).unwrap_err();
    let message = ProblemList(&err).to_string();
    assert_eq!(
      message,
      "Missing: AWS_REGION\nStill the .env.example placeholder: NEON_AUTH_ADMIN_PASSWORD"
    );
    assert!(!message.contains("secret_value"));
  }

  #[test]
  fn defaults_dns_fallback_when_unset_or_blank() {
    let path = std::path::Path::new("C:/data/dns-last-good.json");
    let extra = sidecar_defaults(&parse_dotenv("A=1
"), Some(path));
    assert_eq!(
      extra,
      vec![
        (DNS_FALLBACK_KEY.to_string(), DEFAULT_DNS_FALLBACK_SERVERS.to_string()),
        (DNS_LAST_GOOD_KEY.to_string(), "C:/data/dns-last-good.json".to_string()),
      ]
    );
    let blank = sidecar_defaults(&parse_dotenv("DNS_FALLBACK_SERVERS=
"), None);
    assert_eq!(
      blank,
      vec![(DNS_FALLBACK_KEY.to_string(), DEFAULT_DNS_FALLBACK_SERVERS.to_string())]
    );
  }

  #[test]
  fn keeps_dns_settings_from_the_file() {
    let vars = parse_dotenv("DNS_FALLBACK_SERVERS=off
DNS_LAST_GOOD_FILE=D:/x.json
");
    let path = std::path::Path::new("C:/data/dns-last-good.json");
    assert!(sidecar_defaults(&vars, Some(path)).is_empty());
    let custom = parse_dotenv("DNS_FALLBACK_SERVERS=10.0.0.53
");
    assert_eq!(sidecar_defaults(&custom, None), vec![]);
  }
}
