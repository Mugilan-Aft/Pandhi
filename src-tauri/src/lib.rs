mod env_config;
mod port;
mod printing;
mod protect;
mod update;

use std::collections::BTreeMap;
use std::fs;
use std::io::{Read, Write};
use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use serde::Serialize;
use tauri::{AppHandle, Manager, RunEvent, WebviewUrl, WebviewWindowBuilder};
use tauri_plugin_shell::process::{CommandChild, CommandEvent};
use tauri_plugin_shell::ShellExt;

use env_config::{decode_text, parse_dotenv, sidecar_defaults, validate_env, ProblemList};

/// A settings file is a few KiB; refuse anything far larger.
const MAX_ENV_BYTES: usize = 64 * 1024;

#[derive(Default)]
struct DesktopState {
  child: Mutex<Option<CommandChild>>,
  /// True while the server is starting or running: one start at a time.
  busy: AtomicBool,
  status: Mutex<DesktopStatus>,
  /// The local server's port once it answers; the update check asks it for
  /// the database's schema version.
  port: Mutex<Option<u16>>,
}

#[derive(Clone, Copy, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
enum Phase {
  #[default]
  Starting,
  Setup,
  Running,
}

/// What the local pages (index.html, setup.html) may know. Paths and key
/// names only, never a value.
#[derive(Clone, Default, Serialize)]
#[serde(rename_all = "camelCase")]
struct DesktopStatus {
  phase: Phase,
  problems: Option<String>,
  checked: Vec<String>,
  save_path: Option<String>,
}

/// The print helper modes (`--pos-print`, `--pos-printers`), or None to
/// start the app. See src/printing.rs.
pub fn helper_mode(args: &[String]) -> Option<i32> {
  printing::run_cli(args).or_else(|| protect::run_cli(args))
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
  tauri::Builder::default()
    .plugin(tauri_plugin_shell::init())
    .manage(DesktopState::default())
    .manage(update::UpdateState::default())
    .invoke_handler(tauri::generate_handler![
      desktop_status,
      save_env,
      update::update_status,
      update::update_install
    ])
    .setup(|app| {
      if cfg!(debug_assertions) {
        app.handle().plugin(
          tauri_plugin_log::Builder::default()
            .level(log::LevelFilter::Info)
            .build(),
        )?;
        return Ok(());
      }
      begin(app.handle().clone());
      update::init(app.handle())?;
      Ok(())
    })
    .build(tauri::generate_context!())
    .expect("error while building Annamithra POS")
    .run(|app_handle, event| {
      if let RunEvent::Exit = event {
        kill_child(&app_handle.state::<DesktopState>());
      }
    });
}

/// Finds a usable settings file and starts the server, or leaves the window
/// on the first-run screen. index.html asks `desktop_status` and moves to
/// setup.html when the phase is `setup`.
fn begin(app: AppHandle) {
  let candidates = env_candidates(&app);
  let state = app.state::<DesktopState>();
  match choose_env(&candidates) {
    EnvChoice::Ready {
      path,
      vars,
      skipped,
    } => {
      if !skipped.is_empty() {
        write_error_log(&format!(
          "Skipped settings files that are not usable:\n\n{}\n\nUsing {}",
          skipped.join("\n\n"),
          path.display()
        ));
      }
      state.busy.store(true, Ordering::SeqCst);
      thread::spawn(move || {
        if let Err(message) = boot(&app, &path, vars) {
          show_fatal(&message);
          app.exit(1);
        }
      });
    }
    EnvChoice::Setup { problems } => {
      if let Some(problems) = &problems {
        write_error_log(&format!(
          "The POS settings are not usable. Fix these keys on the setup screen:\n\n{problems}"
        ));
      }
      let save_path = save_target(&app).map(|p| p.display().to_string());
      if let Ok(mut status) = state.status.lock() {
        *status = DesktopStatus {
          phase: Phase::Setup,
          problems,
          checked: candidates.iter().map(|p| p.display().to_string()).collect(),
          save_path,
        };
      }
    }
  }
}

enum EnvChoice {
  Ready {
    path: PathBuf,
    vars: BTreeMap<String, String>,
    skipped: Vec<String>,
  },
  Setup {
    problems: Option<String>,
  },
}

/// The first candidate that passes validation wins. A broken file earlier in
/// the list is skipped (and logged), so saving from the setup screen fixes
/// the next launch even when an old file sits next to the .exe.
fn choose_env(candidates: &[PathBuf]) -> EnvChoice {
  let mut invalid: Vec<String> = Vec::new();
  for path in candidates.iter().filter(|p| p.is_file()) {
    let note = match load_dotenv(path) {
      Err(_) => "Could not be read.".to_string(),
      Ok(vars) => match validate_env(&vars) {
        Ok(()) => {
          return EnvChoice::Ready {
            path: path.clone(),
            vars,
            skipped: invalid,
          }
        }
        Err(problems) => ProblemList(&problems).to_string(),
      },
    };
    invalid.push(format!("{}\n{note}", path.display()));
  }
  EnvChoice::Setup {
    problems: (!invalid.is_empty()).then(|| invalid.join("\n\n")),
  }
}

#[tauri::command]
fn desktop_status(state: tauri::State<'_, DesktopState>) -> DesktopStatus {
  state
    .status
    .lock()
    .map(|status| status.clone())
    .unwrap_or_default()
}

/// Validates pasted settings, writes them to `<app config>/.env` and starts
/// the server. Errors name keys only.
#[tauri::command]
async fn save_env(app: AppHandle, contents: String) -> Result<(), String> {
  if contents.len() > MAX_ENV_BYTES {
    return Err("That is too large to be a POS settings file.".into());
  }
  let vars = parse_dotenv(&contents);
  if let Err(problems) = validate_env(&vars) {
    let list = ProblemList(&problems).to_string();
    write_error_log(&format!("The pasted settings were not saved:\n\n{list}"));
    return Err(list);
  }

  let state = app.state::<DesktopState>();
  let in_setup = state
    .status
    .lock()
    .map(|status| status.phase == Phase::Setup)
    .unwrap_or(false);
  if !in_setup || state.busy.swap(true, Ordering::SeqCst) {
    return Err("The POS is already starting.".into());
  }

  let handle = app.clone();
  let result = tauri::async_runtime::spawn_blocking(move || {
    let target =
      save_target(&handle).ok_or_else(|| "The settings folder could not be found.".to_string())?;
    write_env_file(&target, &contents)
      .map_err(|err| format!("Could not save {}: {err}", target.display()))?;
    boot(&handle, &target, vars)
  })
  .await
  .unwrap_or_else(|err| Err(format!("Setup stopped unexpectedly: {err}")));

  if let Err(message) = &result {
    write_error_log(message);
    state.busy.store(false, Ordering::SeqCst);
  }
  result
}

fn save_target(app: &AppHandle) -> Option<PathBuf> {
  app.path().app_config_dir().ok().map(|dir| dir.join(".env"))
}

fn write_env_file(target: &Path, contents: &str) -> std::io::Result<()> {
  if let Some(dir) = target.parent() {
    fs::create_dir_all(dir)?;
  }
  let temp = target.with_extension("env.tmp");
  fs::write(&temp, contents)?;
  // Replaces an existing file on Windows too.
  fs::rename(&temp, target)
}

/// Starts the sidecar, waits for it to answer, then opens the till. Blocks;
/// call it off the main thread.
fn boot(app: &AppHandle, env_file: &Path, vars: BTreeMap<String, String>) -> Result<(), String> {
  let state = app.state::<DesktopState>();
  let started = start_desktop_server(app, &state, env_file, vars);
  match started {
    Ok(()) => {
      if let Ok(mut status) = state.status.lock() {
        *status = DesktopStatus {
          phase: Phase::Running,
          ..DesktopStatus::default()
        };
      }
      Ok(())
    }
    Err(err) => {
      kill_child(&state);
      state.busy.store(false, Ordering::SeqCst);
      Err(err.to_string())
    }
  }
}

/// The local server's port, once it has answered.
pub(crate) fn server_port(app: &AppHandle) -> Option<u16> {
  app.state::<DesktopState>().port.lock().ok().and_then(|port| *port)
}

/// Stops the Node server and waits until the process has gone, so no file in
/// the install folder stays locked while the update installer runs.
pub(crate) fn stop_server(app: &AppHandle) {
  let state = app.state::<DesktopState>();
  let child = state.child.lock().ok().and_then(|mut guard| guard.take());
  let Some(child) = child else {
    return;
  };
  #[cfg(windows)]
  {
    use windows_sys::Win32::Foundation::CloseHandle;
    use windows_sys::Win32::System::Threading::{
      OpenProcess, WaitForSingleObject, PROCESS_SYNCHRONIZE,
    };
    // Opened before the kill, so the wait is for this process and not a
    // later one that reuses its id.
    let process = unsafe { OpenProcess(PROCESS_SYNCHRONIZE, 0, child.pid()) };
    let _ = child.kill();
    if !process.is_null() {
      unsafe {
        WaitForSingleObject(process, 10_000);
        CloseHandle(process);
      }
    }
  }
  #[cfg(not(windows))]
  {
    let _ = child.kill();
  }
}

/// `logs` next to the .exe: kept by every install and update (the installer
/// replaces only its own files; see windows/hooks.nsh).
pub(crate) fn log_dir() -> Option<PathBuf> {
  std::env::current_exe()
    .ok()
    .and_then(|exe| exe.parent().map(|dir| dir.join("logs")))
}

/// The server log, in `logs`; inside the server folder only if that fails.
fn server_log_path(server_dir: &Path) -> PathBuf {
  log_dir()
    .filter(|dir| fs::create_dir_all(dir).is_ok())
    .unwrap_or_else(|| server_dir.to_path_buf())
    .join("next-server.log")
}

fn kill_child(state: &DesktopState) {
  let child = state.child.lock().ok().and_then(|mut guard| guard.take());
  if let Some(child) = child {
    let _ = child.kill();
  }
}

fn start_desktop_server(
  app: &AppHandle,
  state: &DesktopState,
  env_file: &Path,
  vars: BTreeMap<String, String>,
) -> Result<(), Box<dyn std::error::Error>> {
  let server_dir = resource_server_dir(app)?;
  let port = claim_port(&vars)?;
  let exited = Arc::new(AtomicBool::new(false));
  let child = spawn_next_server(app, &server_dir, port, vars, exited.clone())?;
  // Kept in state at once so quitting during start-up still stops it.
  if let Ok(mut guard) = state.child.lock() {
    *guard = Some(child);
  }
  if let Err(err) = wait_for_http(port, Duration::from_secs(90), &exited) {
    let log_path = server_log_path(&server_dir);
    let log_tail = tail_lines(&log_path, 15);
    return Err(
      format!(
        "{err}\n\nSettings file: {}\n\nLast lines of {}:\n{log_tail}",
        env_file.display(),
        log_path.display()
      )
      .into(),
    );
  }
  if let Ok(mut guard) = state.port.lock() {
    *guard = Some(port);
  }

  let url = format!("http://127.0.0.1:{port}/");
  if let Some(window) = app.get_webview_window("main") {
    window.navigate(url.parse()?)?;
  } else {
    WebviewWindowBuilder::new(app, "main", WebviewUrl::External(url.parse()?))
      .title("Annamithra POS")
      .inner_size(1366.0, 768.0)
      .min_inner_size(1024.0, 700.0)
      .maximized(true)
      .resizable(true)
      .build()?;
  }
  Ok(())
}

fn error_log_path() -> Option<PathBuf> {
  std::env::current_exe()
    .ok()
    .and_then(|exe| exe.parent().map(|dir| dir.join("desktop-error.log")))
}

/// Messages passed here hold paths and key names, never values.
fn write_error_log(message: &str) {
  if let Some(path) = error_log_path() {
    let _ = fs::write(path, format!("{message}\n"));
  }
}

fn show_fatal(message: &str) {
  write_error_log(message);
  #[cfg(windows)]
  {
    let escaped = message.replace('\'', "''");
    let script = format!(
      "Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.MessageBox]::Show('{escaped}','Annamithra POS',[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null"
    );
    let _ = std::process::Command::new("powershell.exe")
      .args(["-NoProfile", "-NonInteractive", "-Command", &script])
      .status();
  }
  #[cfg(not(windows))]
  {
    eprintln!("Annamithra POS: {message}");
  }
}

/// The till's address must stay the same between launches: the browser keeps
/// open carts in localStorage, which belongs to one origin (host and port).
/// So a busy port stops the start with a clear message; it is never swapped
/// for another one silently. See src/port.rs.
fn claim_port(vars: &BTreeMap<String, String>) -> Result<u16, String> {
  let port = port::configured_port(vars)?;
  if TcpListener::bind(("127.0.0.1", port)).is_ok() {
    return Ok(port);
  }
  let configured = vars
    .get(port::PORT_KEY)
    .is_some_and(|v| !v.trim().is_empty());
  Err(port::port_busy_message(
    port,
    answers_like_pos(port),
    configured,
  ))
}

/// The health probe, shared with `wait_for_http`. CRLF line ends: Node's HTTP
/// parser rejects bare LF.
const HEALTH_REQUEST: &[u8] =
  b"GET /api/health HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n";

/// True when whatever holds the port answers /api/health like the till.
fn answers_like_pos(port: u16) -> bool {
  let Ok(mut stream) = std::net::TcpStream::connect(("127.0.0.1", port)) else {
    return false;
  };
  let _ = stream.set_read_timeout(Some(Duration::from_millis(1500)));
  let _ = stream.write_all(HEALTH_REQUEST);
  let mut reply = Vec::new();
  let _ = stream.take(4096).read_to_end(&mut reply);
  String::from_utf8_lossy(&reply).contains("\"status\":\"ok\"")
}

fn tail_lines(path: &Path, count: usize) -> String {
  let Ok(raw) = fs::read_to_string(path) else {
    return "(no log written)".into();
  };
  let lines: Vec<&str> = raw.lines().collect();
  let start = lines.len().saturating_sub(count);
  let text = lines[start..].join("\n");
  // Keep the message box readable.
  let mut cut = text.len().saturating_sub(1500);
  while !text.is_char_boundary(cut) {
    cut += 1;
  }
  text[cut..].to_string()
}

fn resource_server_dir(app: &AppHandle) -> Result<PathBuf, Box<dyn std::error::Error>> {
  let resource_dir = app.path().resource_dir()?;
  let candidates = [
    resource_dir.join("resources").join("server"),
    resource_dir.join("server"),
  ];
  for candidate in candidates {
    if candidate.join("server.js").is_file() {
      return Ok(candidate);
    }
  }
  Err("Bundled Next.js server was not found under resources/server.".into())
}

/// Where the POS settings file may live, in order. Tauri's
/// `path().executable_dir()` is not supported on Windows (it always errors),
/// so the install folder comes from the running .exe itself.
fn env_candidates(app: &AppHandle) -> Vec<PathBuf> {
  let mut candidates: Vec<PathBuf> = Vec::new();
  if let Some(dir) = std::env::current_exe()
    .ok()
    .and_then(|exe| exe.parent().map(Path::to_path_buf))
  {
    candidates.push(dir.join(".env"));
    candidates.push(dir.join("annamithra-pos.env"));
  }
  if let Ok(config) = app.path().app_config_dir() {
    candidates.push(config.join(".env"));
    candidates.push(config.join("annamithra-pos.env"));
  }
  candidates
}

/// Reads a settings file. UTF-8 (with or without BOM) and the UTF-16 that
/// Notepad saves as "Unicode" both work; see `env_config::parse_dotenv` for
/// the syntax.
fn load_dotenv(path: &Path) -> std::io::Result<BTreeMap<String, String>> {
  let bytes = fs::read(path)?;
  if bytes.len() > MAX_ENV_BYTES {
    return Err(std::io::Error::other("settings file too large"));
  }
  Ok(parse_dotenv(&decode_text(&bytes)))
}

fn spawn_next_server(
  app: &AppHandle,
  server_dir: &Path,
  port: u16,
  vars: BTreeMap<String, String>,
  exited: Arc<AtomicBool>,
) -> Result<CommandChild, Box<dyn std::error::Error>> {
  // Always server.js: the staged tree has a plain node_modules now. An old
  // bootstrap.cjs left by an earlier install must not run.
  let log_path = server_log_path(server_dir);
  // Keep the last launch's log: a problem is often reported after the app
  // has been opened again.
  let _ = fs::rename(&log_path, log_path.with_file_name("next-server.previous.log"));
  let _ = fs::write(&log_path, "");
  let mut command = app.shell().sidecar("node")?;
  command = command
    .current_dir(server_dir)
    .args(["server.js"])
    .env("PORT", port.to_string())
    .env("HOSTNAME", "127.0.0.1")
    .env("NODE_ENV", "production");

  // DNS fallback on by default for tills; last-known-good addresses go in
  // the app data folder, which survives reinstalls.
  let last_good = app.path().app_data_dir().ok().and_then(|dir| {
    fs::create_dir_all(&dir).ok()?;
    Some(dir.join("dns-last-good.json"))
  });
  let defaults = sidecar_defaults(&vars, last_good.as_deref());
  for (key, value) in vars.into_iter().chain(defaults) {
    command = command.env(key, value);
  }
  // Printing: the server spools through this .exe's `--pos-print` helper
  // and keeps the chosen bill printer in the app config folder.
  if let Ok(exe) = std::env::current_exe() {
    command = command.env("POS_SHELL_EXE", exe.display().to_string());
  }
  if let Ok(config) = app.path().app_config_dir() {
    command = command.env("POS_CONFIG_DIR", config.display().to_string());
  }

  // Exports are written here by the server: WebView2 saves only the first
  // download of a session.
  if let Ok(downloads) = app.path().download_dir() {
    command = command.env("POS_DOWNLOADS_DIR", downloads.display().to_string());
  }

  let (mut rx, child) = command.spawn()?;
  tauri::async_runtime::spawn(async move {
    while let Some(event) = rx.recv().await {
      match event {
        CommandEvent::Stderr(line) | CommandEvent::Stdout(line) => {
          let text = String::from_utf8_lossy(&line);
          let _ = fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&log_path)
            .and_then(|mut f| write!(f, "{text}"));
        }
        CommandEvent::Error(err) => {
          let _ = fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&log_path)
            .and_then(|mut f| writeln!(f, "sidecar error: {err}"));
        }
        CommandEvent::Terminated(payload) => {
          exited.store(true, Ordering::SeqCst);
          let _ = fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&log_path)
            .and_then(|mut f| {
              writeln!(
                f,
                "sidecar exited code={:?} signal={:?}",
                payload.code, payload.signal
              )
            });
        }
        _ => {}
      }
    }
  });
  Ok(child)
}

fn wait_for_http(
  port: u16,
  timeout: Duration,
  exited: &AtomicBool,
) -> Result<(), Box<dyn std::error::Error>> {
  let started = Instant::now();
  let address = format!("127.0.0.1:{port}");
  loop {
    if exited.load(Ordering::SeqCst) {
      return Err("The local POS server stopped while starting.".into());
    }
    if started.elapsed() > timeout {
      return Err("The local POS server did not become ready in time.".into());
    }
    if let Ok(mut stream) = std::net::TcpStream::connect(&address) {
      let _ = stream.set_read_timeout(Some(Duration::from_millis(500)));
      let _ = stream.write_all(HEALTH_REQUEST);
      let mut buf = [0_u8; 64];
      if stream.read(&mut buf).is_ok() {
        return Ok(());
      }
    }
    thread::sleep(Duration::from_millis(250));
  }
}
