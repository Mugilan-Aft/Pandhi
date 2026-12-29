fn main() {
  // Each app command gets its own allow-/deny- permission, so the window can
  // only call what capabilities/default.json grants.
  tauri_build::try_build(
    tauri_build::Attributes::new().app_manifest(
      tauri_build::AppManifest::new().commands(&[
        "desktop_status",
        "save_env",
        "update_status",
        "update_install",
      ]),
    ),
  )
  .expect("failed to run tauri-build");
}
