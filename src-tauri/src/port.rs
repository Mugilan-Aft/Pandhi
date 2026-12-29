//! The till's fixed local port. Open carts live in the WebView's
//! localStorage, which belongs to one origin (host *and* port), so the shell
//! never switches ports by itself: a busy port is reported, not worked
//! around. Neon Auth trusts 127.0.0.1 on any port and cookies ignore the
//! port, so only the carts (and the service worker) are at stake.

use std::collections::BTreeMap;

pub const DEFAULT_PORT: u16 = 47613;
pub const PORT_KEY: &str = "POS_PORT";

/// The port from the settings file (`POS_PORT`), else 47613.
pub fn configured_port(vars: &BTreeMap<String, String>) -> Result<u16, String> {
  let Some(raw) = vars.get(PORT_KEY).map(|v| v.trim()).filter(|v| !v.is_empty()) else {
    return Ok(DEFAULT_PORT);
  };
  match raw.parse::<u16>() {
    Ok(port) if port >= 1024 => Ok(port),
    _ => Err(format!(
      "{PORT_KEY} in the settings file must be a port number from 1024 to 65535."
    )),
  }
}

/// What to tell the cashier when the port is taken.
pub fn port_busy_message(port: u16, held_by_pos: bool, configured: bool) -> String {
  let cause = if held_by_pos {
    "Annamithra POS is already open on this PC (check the taskbar), or the last copy is still closing. Use the open window, or wait a few seconds and open the app again.".to_string()
  } else {
    format!("Another program on this PC is using port {port}. Close it and open Annamithra POS again.")
  };
  let advice = if configured {
    format!(
      "This port comes from {PORT_KEY} in the settings file. Change it there only if needed: orders left open under the old port stay with that port."
    )
  } else {
    format!(
      "The till does not switch ports by itself, because open orders are kept in this port's browser storage. If another program must keep port {port}, set {PORT_KEY}=<a free port> in the settings file; orders left open under {port} stay with {port}."
    )
  };
  format!("Annamithra POS could not start: port {port} is already in use.\n\n{cause}\n\n{advice}")
}

#[cfg(test)]
mod tests {
  use super::*;
  use crate::env_config::parse_dotenv;

  #[test]
  fn defaults_to_47613() {
    assert_eq!(configured_port(&parse_dotenv("A=1\n")), Ok(47613));
    assert_eq!(configured_port(&parse_dotenv("POS_PORT=\n")), Ok(47613));
  }

  #[test]
  fn reads_a_valid_override() {
    assert_eq!(configured_port(&parse_dotenv("POS_PORT=48000\n")), Ok(48000));
  }

  #[test]
  fn rejects_bad_overrides() {
    for bad in ["POS_PORT=80", "POS_PORT=70000", "POS_PORT=abc", "POS_PORT=0"] {
      assert!(configured_port(&parse_dotenv(bad)).is_err(), "{bad}");
    }
  }

  #[test]
  fn says_why_and_what_to_do() {
    let own = port_busy_message(47613, true, false);
    assert!(own.contains("already open"));
    assert!(own.contains("does not switch ports"));
    let other = port_busy_message(47613, false, false);
    assert!(other.contains("Another program"));
    assert!(other.contains("POS_PORT=<a free port>"));
    let configured = port_busy_message(48000, false, true);
    assert!(configured.contains("comes from POS_PORT"));
  }
}
