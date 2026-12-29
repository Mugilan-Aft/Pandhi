// Prevents additional console window on Windows in release, DO NOT REMOVE!!
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
  // `--pos-print` / `--pos-printers`: the local server's print helper.
  // Runs and exits before Tauri starts, so no window opens.
  let args: Vec<String> = std::env::args().collect();
  if let Some(code) = app_lib::helper_mode(&args) {
    std::process::exit(code);
  }
  app_lib::run();
}
