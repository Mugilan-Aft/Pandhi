//! In-app updates (docs/desktop-updates.md).
//!
//! Checks the releases endpoint 30 seconds after start and every 6 hours,
//! silently: a failed check (offline, DNS, the endpoint down) is logged to
//! `logs\update.log` and never shown. The till's page sees only two commands,
//! `update_status` and `update_install`, granted to its origin in
//! capabilities/updates.json. Who may press Install is the page's decision
//! (owners and managers); the command installs only a release that was
//! published and signed with the release key, and only when the database is
//! new enough for it.

use std::fs;
use std::io::{Read, Write};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::thread;
use std::time::Duration;

use serde::Serialize;
use serde_json::Value;
use tauri::ipc::Channel;
use tauri::{AppHandle, Manager};
use tauri_plugin_updater::{Update, Updater, UpdaterExt};

const FIRST_CHECK_AFTER: Duration = Duration::from_secs(30);
const CHECK_EVERY: Duration = Duration::from_secs(6 * 60 * 60);
/// For the small `latest.json` request only; the download has no limit.
const CHECK_TIMEOUT: Duration = Duration::from_secs(30);
/// Progress messages at most once per this many bytes.
const PROGRESS_STEP: u64 = 1024 * 1024;

#[derive(Default)]
pub struct UpdateState {
  /// The build carries an updater public key; local builds do not.
  enabled: AtomicBool,
  installing: AtomicBool,
  pending: Mutex<Option<Update>>,
}

/// What the release announces, read from its `latest.json`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReleaseInfo {
  pub version: String,
  pub notes: Option<String>,
  /// Lowest database schema the release runs on; None when not announced.
  pub required_schema: Option<u32>,
  pub mandatory: bool,
}

impl ReleaseInfo {
  /// `latest.json` keeps fields the updater does not know in `raw_json`;
  /// CI adds `requiredSchema` and `mandatory` there.
  pub fn from_manifest(version: &str, notes: Option<&str>, raw: &Value) -> Self {
    let required_schema = match raw.get("requiredSchema") {
      None | Some(Value::Null) => None,
      // A malformed value must never make a release installable.
      Some(value) => Some(
        value
          .as_u64()
          .and_then(|n| u32::try_from(n).ok())
          .unwrap_or(u32::MAX),
      ),
    };
    ReleaseInfo {
      version: version.to_string(),
      notes: notes
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .map(str::to_string),
      required_schema,
      mandatory: raw.get("mandatory").and_then(Value::as_bool) == Some(true),
    }
  }
}

/// Whether a release needing `required` may be installed on a database at
/// `live`. Same rule as `releaseFitsDatabase` in src/lib/schema-version.ts.
pub fn fits_database(required: Option<u32>, live: Option<u32>) -> bool {
  match required {
    None | Some(0) => true,
    Some(required) => live.is_some_and(|live| live >= required),
  }
}

#[derive(Clone, Debug, Default, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct UpdateStatus {
  pub enabled: bool,
  /// A newer release was found. Offer it only when `compatible` is true too.
  pub available: bool,
  pub version: Option<String>,
  pub current_version: String,
  pub notes: Option<String>,
  pub mandatory: bool,
  pub required_schema: Option<u32>,
  pub live_schema: Option<u32>,
  pub compatible: bool,
  pub installing: bool,
}

pub fn status_for(
  enabled: bool,
  current_version: &str,
  release: Option<&ReleaseInfo>,
  live_schema: Option<u32>,
  installing: bool,
) -> UpdateStatus {
  let Some(release) = release.filter(|_| enabled) else {
    return UpdateStatus {
      enabled,
      current_version: current_version.to_string(),
      live_schema,
      installing,
      ..UpdateStatus::default()
    };
  };
  UpdateStatus {
    enabled,
    available: true,
    version: Some(release.version.clone()),
    current_version: current_version.to_string(),
    notes: release.notes.clone(),
    mandatory: release.mandatory,
    required_schema: release.required_schema,
    live_schema,
    compatible: fits_database(release.required_schema, live_schema),
    installing,
  }
}

#[derive(Clone, Debug, Serialize, PartialEq, Eq)]
#[serde(tag = "phase", rename_all = "camelCase")]
pub enum Progress {
  #[serde(rename_all = "camelCase")]
  Downloading { downloaded: u64, total: Option<u64> },
  Installing,
}

pub enum CheckOutcome {
  Available(Box<Update>),
  UpToDate,
  /// Offline, DNS, a bad manifest: logged, never shown.
  Failed(String),
}

pub async fn check_once(updater: &Updater) -> CheckOutcome {
  match updater.check().await {
    Ok(Some(update)) => CheckOutcome::Available(Box::new(update)),
    Ok(None) => CheckOutcome::UpToDate,
    Err(err) => CheckOutcome::Failed(err.to_string()),
  }
}

/// True when the build's config carries an updater public key.
pub fn configured(app: &AppHandle) -> bool {
  app
    .config()
    .plugins
    .0
    .get("updater")
    .and_then(|updater| updater.get("pubkey"))
    .and_then(Value::as_str)
    .is_some_and(|key| !key.trim().is_empty())
}

/// Loads the updater plugin and starts the check loop. Without a public key
/// (local builds) updates stay off and the page shows nothing.
pub fn init(app: &AppHandle) -> tauri::Result<()> {
  if !configured(app) {
    return Ok(());
  }
  app.plugin(tauri_plugin_updater::Builder::new().build())?;
  app.state::<UpdateState>().enabled.store(true, Ordering::SeqCst);
  let handle = app.clone();
  thread::spawn(move || {
    thread::sleep(FIRST_CHECK_AFTER);
    loop {
      tauri::async_runtime::block_on(check_and_remember(&handle));
      thread::sleep(CHECK_EVERY);
    }
  });
  Ok(())
}

fn updater(app: &AppHandle) -> Result<Updater, String> {
  let handle = app.clone();
  app
    .updater_builder()
    .timeout(CHECK_TIMEOUT)
    // Windows ends the app with process::exit right after starting the
    // installer, so the usual exit hook never runs: stop the server here.
    .on_before_exit(move || crate::stop_server(&handle))
    .build()
    .map_err(|err| err.to_string())
}

async fn check_and_remember(app: &AppHandle) {
  let state = app.state::<UpdateState>();
  if state.installing.load(Ordering::SeqCst) {
    return;
  }
  let outcome = match updater(app) {
    Ok(updater) => check_once(&updater).await,
    Err(err) => CheckOutcome::Failed(err),
  };
  match outcome {
    CheckOutcome::Available(update) => {
      log_update(&format!("update {} is available", update.version));
      if let Ok(mut pending) = state.pending.lock() {
        *pending = Some(*update);
      }
    }
    CheckOutcome::UpToDate => {
      if let Ok(mut pending) = state.pending.lock() {
        *pending = None;
      }
    }
    // Keep what an earlier check found: a till offline for a while still
    // offers it, and installing fails quietly if the download cannot start.
    CheckOutcome::Failed(err) => log_update(&format!("update check failed: {err}")),
  }
}

fn release_of(update: &Update) -> ReleaseInfo {
  ReleaseInfo::from_manifest(&update.version, update.body.as_deref(), &update.raw_json)
}

#[tauri::command]
pub async fn update_status(app: AppHandle) -> UpdateStatus {
  let state = app.state::<UpdateState>();
  let enabled = state.enabled.load(Ordering::SeqCst);
  let release = state
    .pending
    .lock()
    .ok()
    .and_then(|pending| pending.as_ref().map(release_of));
  let live = if release.is_some() {
    live_schema_async(&app).await
  } else {
    None
  };
  status_for(
    enabled,
    &app.package_info().version.to_string(),
    release.as_ref(),
    live,
    state.installing.load(Ordering::SeqCst),
  )
}

#[tauri::command]
pub async fn update_install(app: AppHandle, on_progress: Channel<Progress>) -> Result<(), String> {
  let state = app.state::<UpdateState>();
  if !state.enabled.load(Ordering::SeqCst) {
    return Err("Updates are not set up in this build.".into());
  }
  let Some(mut update) = state.pending.lock().ok().and_then(|pending| pending.clone()) else {
    return Err("No update is waiting.".into());
  };
  let release = release_of(&update);
  if !fits_database(release.required_schema, live_schema_async(&app).await) {
    return Err("This update needs a server update first. Ask your admin.".into());
  }
  if state.installing.swap(true, Ordering::SeqCst) {
    return Err("The update is already being installed.".into());
  }

  // The check's timeout is for latest.json; the installer may take minutes.
  update.timeout = None;
  log_update(&format!("installing update {}", update.version));
  let mut downloaded: u64 = 0;
  let mut reported: u64 = 0;
  let progress = on_progress.clone();
  let result = update
    .download_and_install(
      |chunk, total| {
        downloaded += chunk as u64;
        if downloaded - reported >= PROGRESS_STEP || total == Some(downloaded) {
          reported = downloaded;
          let _ = progress.send(Progress::Downloading { downloaded, total });
        }
      },
      || {
        let _ = on_progress.send(Progress::Installing);
      },
    )
    .await;

  // On Windows a successful install ends the app before this point.
  state.installing.store(false, Ordering::SeqCst);
  match result {
    Ok(()) => Ok(()),
    Err(err) => {
      log_update(&format!("update {} failed: {err}", release.version));
      Err("The update could not be installed. The till keeps working on this version; try again later.".into())
    }
  }
}

async fn live_schema_async(app: &AppHandle) -> Option<u32> {
  let port = crate::server_port(app)?;
  tauri::async_runtime::spawn_blocking(move || live_schema(port))
    .await
    .ok()
    .flatten()
}

/// The database's schema version, from the local server's /api/schema.
/// HTTP/1.0, so Node answers without chunked encoding.
fn live_schema(port: u16) -> Option<u32> {
  let mut stream = std::net::TcpStream::connect(("127.0.0.1", port)).ok()?;
  stream.set_read_timeout(Some(Duration::from_secs(6))).ok()?;
  stream
    .write_all(b"GET /api/schema HTTP/1.0\r\nHost: 127.0.0.1\r\nAccept: application/json\r\n\r\n")
    .ok()?;
  let mut reply = Vec::new();
  stream.take(16 * 1024).read_to_end(&mut reply).ok()?;
  schema_from_reply(&String::from_utf8_lossy(&reply))
}

pub fn schema_from_reply(reply: &str) -> Option<u32> {
  let (head, body) = reply.split_once("\r\n\r\n")?;
  if !head.starts_with("HTTP/1.") || !head.split_whitespace().nth(1).is_some_and(|code| code == "200") {
    return None;
  }
  let json: Value = serde_json::from_str(body.trim()).ok()?;
  json.get("schema")?.as_u64().and_then(|n| u32::try_from(n).ok())
}

/// Appends a line to `logs\update.log` next to the .exe. Never fails.
fn log_update(message: &str) {
  let Some(dir) = crate::log_dir() else {
    return;
  };
  let _ = fs::create_dir_all(&dir);
  let _ = fs::OpenOptions::new()
    .create(true)
    .append(true)
    .open(dir.join("update.log"))
    .and_then(|mut file| writeln!(file, "{} {message}", unix_seconds()));
}

fn unix_seconds() -> u64 {
  std::time::SystemTime::now()
    .duration_since(std::time::UNIX_EPOCH)
    .map(|elapsed| elapsed.as_secs())
    .unwrap_or_default()
}

#[cfg(test)]
mod tests {
  use super::*;
  use serde_json::json;

  fn release(required_schema: Option<u32>, mandatory: bool) -> ReleaseInfo {
    ReleaseInfo {
      version: "0.7.0".into(),
      notes: Some("Faster printing".into()),
      required_schema,
      mandatory,
    }
  }

  #[test]
  fn reads_extra_manifest_fields() {
    let raw = json!({ "version": "0.7.0", "requiredSchema": 3, "mandatory": true });
    let info = ReleaseInfo::from_manifest("0.7.0", Some(" Notes "), &raw);
    assert_eq!(info.required_schema, Some(3));
    assert!(info.mandatory);
    assert_eq!(info.notes.as_deref(), Some("Notes"));
  }

  #[test]
  fn missing_fields_mean_no_requirement_and_not_mandatory() {
    let info = ReleaseInfo::from_manifest("0.7.0", Some("  "), &json!({}));
    assert_eq!(info.required_schema, None);
    assert!(!info.mandatory);
    assert_eq!(info.notes, None);
  }

  #[test]
  fn malformed_schema_never_fits() {
    for bad in [json!("3"), json!(-1), json!(2.5), json!(u64::MAX)] {
      let info = ReleaseInfo::from_manifest("0.7.0", None, &json!({ "requiredSchema": bad }));
      assert!(!fits_database(info.required_schema, Some(1000)), "{bad}");
    }
  }

  #[test]
  fn compatibility_gate() {
    assert!(fits_database(Some(2), Some(2)));
    assert!(fits_database(Some(2), Some(5)));
    assert!(!fits_database(Some(3), Some(2)), "schema too new");
    assert!(!fits_database(Some(1), None), "unknown live schema");
    assert!(fits_database(None, None));
    assert!(fits_database(Some(0), None));
  }

  #[test]
  fn status_offers_only_a_compatible_release() {
    let ok = status_for(true, "0.6.0", Some(&release(Some(1), false)), Some(1), false);
    assert!(ok.available && ok.compatible);
    assert_eq!(ok.version.as_deref(), Some("0.7.0"));

    let too_new = status_for(true, "0.6.0", Some(&release(Some(2), false)), Some(1), false);
    assert!(too_new.available && !too_new.compatible);

    let none = status_for(true, "0.6.0", None, None, false);
    assert!(!none.available && !none.compatible);
  }

  #[test]
  fn disabled_build_offers_nothing() {
    let status = status_for(false, "0.6.0", Some(&release(None, true)), Some(9), false);
    assert!(!status.enabled && !status.available && !status.mandatory);
  }

  #[test]
  fn status_serializes_for_the_page() {
    let status = status_for(true, "0.6.0", Some(&release(Some(1), true)), Some(1), false);
    let value = serde_json::to_value(status).unwrap();
    assert_eq!(value["currentVersion"], "0.6.0");
    assert_eq!(value["requiredSchema"], 1);
    assert_eq!(value["liveSchema"], 1);
    assert_eq!(value["mandatory"], true);
    let progress = serde_json::to_value(Progress::Downloading { downloaded: 5, total: Some(9) }).unwrap();
    assert_eq!(progress, json!({ "phase": "downloading", "downloaded": 5, "total": 9 }));
    assert_eq!(serde_json::to_value(Progress::Installing).unwrap(), json!({ "phase": "installing" }));
  }

  #[test]
  fn parses_the_schema_reply() {
    let reply = "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\n\r\n{\"schema\":4,\"required\":4}";
    assert_eq!(schema_from_reply(reply), Some(4));
    let offline = "HTTP/1.1 200 OK\r\n\r\n{\"schema\":null,\"required\":4}";
    assert_eq!(schema_from_reply(offline), None);
    assert_eq!(schema_from_reply("HTTP/1.1 500 Internal Server Error\r\n\r\n{\"schema\":4}"), None);
    assert_eq!(schema_from_reply("garbage"), None);
  }
}

/// The real updater plugin against a local HTTP endpoint, with a throwaway
/// key (tests/fixtures/updater; its private half was never kept). Nothing is
/// installed: `download` stops after verifying the signature.
#[cfg(test)]
mod endpoint_tests {
  use super::*;
  use serde_json::json;
  use std::io::{BufRead, BufReader};
  use std::net::TcpListener;
  use std::sync::Arc;
  use tauri::test::{mock_builder, mock_context, noop_assets, MockRuntime};

  const PUBKEY: &str = include_str!("../tests/fixtures/updater/test.key.pub");
  const PAYLOAD: &[u8] = include_bytes!("../tests/fixtures/updater/payload.bin");
  const SIG_9_9_9: &str = include_str!("../tests/fixtures/updater/payload.9.9.9.sig");
  const SIG_1_0_0: &str = include_str!("../tests/fixtures/updater/payload.1.0.0.sig");

  /// Serves /latest.json and /payload on 127.0.0.1 until the test ends.
  struct Endpoint {
    port: u16,
  }

  impl Endpoint {
    fn url(&self, path: &str) -> String {
      format!("http://127.0.0.1:{}{path}", self.port)
    }
  }

  fn manifest_for(port: u16, version: &str, signature: &str, extra: &Value) -> Value {
    let url = format!("http://127.0.0.1:{port}/payload");
    let entry = json!({ "url": url, "signature": signature.trim() });
    let mut manifest = json!({
      "version": version,
      "notes": "Test release",
      "pub_date": "2026-12-11T10:00:00Z",
      "platforms": {
        "windows-x86_64": entry.clone(),
        "linux-x86_64": entry.clone(),
        "darwin-aarch64": entry.clone(),
        "darwin-x86_64": entry
      }
    });
    if let (Some(target), Some(extra)) = (manifest.as_object_mut(), extra.as_object()) {
      target.extend(extra.clone());
    }
    manifest
  }

  fn serve(version: &str, signature: &str, extra: Value, payload: Vec<u8>) -> Endpoint {
    let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
    let port = listener.local_addr().unwrap().port();
    let manifest = Arc::new(manifest_for(port, version, signature, &extra).to_string().into_bytes());
    let payload = Arc::new(payload);
    thread::spawn(move || {
      for mut stream in listener.incoming().flatten() {
        let mut first = String::new();
        let mut reader = BufReader::new(stream.try_clone().unwrap());
        let _ = reader.read_line(&mut first);
        loop {
          let mut line = String::new();
          if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
            break;
          }
        }
        let (status, body, kind): (&str, &[u8], &str) = if first.starts_with("GET /latest.json") {
          ("200 OK", manifest.as_slice(), "application/json")
        } else if first.starts_with("GET /payload") {
          ("200 OK", payload.as_slice(), "application/octet-stream")
        } else {
          ("404 Not Found", b"", "text/plain")
        };
        let head = format!(
          "HTTP/1.1 {status}\r\nContent-Type: {kind}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
          body.len()
        );
        let _ = stream.write_all(head.as_bytes());
        let _ = stream.write_all(body);
      }
    });
    Endpoint { port }
  }

  fn app() -> tauri::App<MockRuntime> {
    let mut context = mock_context(noop_assets());
    context.config_mut().plugins.0.insert(
      "updater".into(),
      json!({
        "pubkey": PUBKEY.trim(),
        "endpoints": [],
        // The test endpoint is plain http on 127.0.0.1; release builds use https.
        "dangerousInsecureTransportProtocol": true,
        "requireSignedVersion": true
      }),
    );
    mock_builder()
      .plugin(tauri_plugin_updater::Builder::new().build())
      .build(context)
      .unwrap()
  }

  fn updater_for(app: &tauri::App<MockRuntime>, endpoint: &str) -> Updater {
    app
      .updater_builder()
      .endpoints(vec![endpoint.parse().unwrap()])
      .unwrap()
      .timeout(Duration::from_secs(5))
      .build()
      .unwrap()
  }

  fn check(app: &tauri::App<MockRuntime>, endpoint: &Endpoint) -> CheckOutcome {
    let updater = updater_for(app, &endpoint.url("/latest.json"));
    tauri::async_runtime::block_on(check_once(&updater))
  }

  fn download(update: &Update) -> Result<Vec<u8>, String> {
    tauri::async_runtime::block_on(update.download(|_, _| {}, || {})).map_err(|err| err.to_string())
  }

  #[test]
  fn available_release_downloads_and_verifies() {
    let app = app();
    let endpoint = serve("9.9.9", SIG_9_9_9, json!({ "requiredSchema": 1, "mandatory": true }), PAYLOAD.to_vec());
    let CheckOutcome::Available(update) = check(&app, &endpoint) else {
      panic!("expected an update");
    };
    let info = release_of(&update);
    assert_eq!(info.version, "9.9.9");
    assert_eq!(info.required_schema, Some(1));
    assert!(info.mandatory);
    assert!(fits_database(info.required_schema, Some(1)));
    assert_eq!(download(&update).unwrap(), PAYLOAD);
  }

  #[test]
  fn same_or_older_version_is_up_to_date() {
    let app = app();
    // The mock app is 0.1.0.
    for version in ["0.1.0", "0.0.9"] {
      let endpoint = serve(version, SIG_9_9_9, json!({}), PAYLOAD.to_vec());
      assert!(matches!(check(&app, &endpoint), CheckOutcome::UpToDate), "{version}");
    }
  }

  #[test]
  fn offline_check_fails_quietly() {
    let app = app();
    // A port nobody listens on.
    let closed = TcpListener::bind(("127.0.0.1", 0)).unwrap().local_addr().unwrap().port();
    let updater = updater_for(&app, &format!("http://127.0.0.1:{closed}/latest.json"));
    assert!(matches!(
      tauri::async_runtime::block_on(check_once(&updater)),
      CheckOutcome::Failed(_)
    ));
    // An unresolvable host (DNS failure) fails the same way.
    let updater = updater_for(&app, "http://updates.invalid/latest.json");
    assert!(matches!(
      tauri::async_runtime::block_on(check_once(&updater)),
      CheckOutcome::Failed(_)
    ));
  }

  #[test]
  fn tampered_package_is_rejected() {
    let app = app();
    let mut tampered = PAYLOAD.to_vec();
    tampered.extend_from_slice(b"injected");
    let endpoint = serve("9.9.9", SIG_9_9_9, json!({}), tampered);
    let CheckOutcome::Available(update) = check(&app, &endpoint) else {
      panic!("expected an update");
    };
    assert!(download(&update).is_err(), "a bad signature must be rejected");
  }

  #[test]
  fn signature_for_another_version_is_rejected() {
    let app = app();
    // A genuine signature, but bound to 1.0.0 while latest.json says 9.9.9.
    let endpoint = serve("9.9.9", SIG_1_0_0, json!({}), PAYLOAD.to_vec());
    let CheckOutcome::Available(update) = check(&app, &endpoint) else {
      panic!("expected an update");
    };
    assert!(download(&update).is_err(), "a downgrade pairing must be rejected");
  }

  #[test]
  fn release_needing_a_newer_schema_is_not_offered() {
    let app = app();
    let endpoint = serve("9.9.9", SIG_9_9_9, json!({ "requiredSchema": 7 }), PAYLOAD.to_vec());
    let CheckOutcome::Available(update) = check(&app, &endpoint) else {
      panic!("expected an update");
    };
    let info = release_of(&update);
    let status = status_for(true, "0.1.0", Some(&info), Some(6), false);
    assert!(status.available && !status.compatible);
    assert!(!fits_database(info.required_schema, Some(6)));
    assert!(fits_database(info.required_schema, Some(7)));
  }
}
