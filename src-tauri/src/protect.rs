//! Windows data protection (DPAPI) for the local server, as a helper mode of
//! the shell's .exe (docs/desktop-offline.md):
//!
//!   annamithra-pos.exe --pos-protect     plain bytes on stdin -> sealed on stdout
//!   annamithra-pos.exe --pos-unprotect   sealed bytes on stdin -> plain on stdout
//!
//! Sealed for the current Windows user on this PC: the same bytes cannot be
//! opened by another user or on another machine. Used only for one 32-byte key.

use std::io::{Read, Write};

const MAX_BYTES: usize = 4096;

pub fn run_cli(args: &[String]) -> Option<i32> {
  let seal = match args.get(1)?.as_str() {
    "--pos-protect" => true,
    "--pos-unprotect" => false,
    _ => return None,
  };
  let mut input = Vec::new();
  let read = std::io::stdin()
    .take(MAX_BYTES as u64 + 1)
    .read_to_end(&mut input);
  if read.is_err() || input.is_empty() || input.len() > MAX_BYTES {
    return Some(2);
  }
  match native::transform(&input, seal) {
    Some(output) if std::io::stdout().write_all(&output).is_ok() => Some(0),
    _ => Some(1),
  }
}

#[cfg(windows)]
mod native {
  use std::ptr::{null, null_mut};
  use windows_sys::Win32::Foundation::LocalFree;
  use windows_sys::Win32::Security::Cryptography::{
    CryptProtectData, CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
  };

  /// Ties the sealed bytes to this app's use of them.
  const PURPOSE: &[u8] = b"annamithra-pos offline vault v1";

  fn blob(bytes: &[u8]) -> CRYPT_INTEGER_BLOB {
    CRYPT_INTEGER_BLOB {
      cbData: bytes.len() as u32,
      pbData: bytes.as_ptr().cast_mut(),
    }
  }

  pub fn transform(input: &[u8], seal: bool) -> Option<Vec<u8>> {
    let source = blob(input);
    let purpose = blob(PURPOSE);
    let mut out = CRYPT_INTEGER_BLOB {
      cbData: 0,
      pbData: null_mut(),
    };
    // SAFETY: the blobs point at slices that outlive the call, and `out` is
    // allocated by Windows and freed with LocalFree below.
    unsafe {
      let ok = if seal {
        CryptProtectData(
          &source,
          null(),
          &purpose,
          null(),
          null(),
          CRYPTPROTECT_UI_FORBIDDEN,
          &mut out,
        )
      } else {
        CryptUnprotectData(
          &source,
          null_mut(),
          &purpose,
          null(),
          null(),
          CRYPTPROTECT_UI_FORBIDDEN,
          &mut out,
        )
      };
      if ok == 0 || out.pbData.is_null() {
        return None;
      }
      let bytes = std::slice::from_raw_parts(out.pbData, out.cbData as usize).to_vec();
      LocalFree(out.pbData.cast());
      Some(bytes)
    }
  }
}

#[cfg(not(windows))]
mod native {
  pub fn transform(_input: &[u8], _seal: bool) -> Option<Vec<u8>> {
    None
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  #[cfg(windows)]
  #[test]
  fn seals_and_opens_for_this_user() {
    let key = [7u8; 32];
    let sealed = native::transform(&key, true).expect("seal");
    assert!(!sealed.windows(key.len()).any(|part| part == key));
    assert_eq!(native::transform(&sealed, false), Some(key.to_vec()));
  }

  #[cfg(windows)]
  #[test]
  fn refuses_changed_bytes() {
    let mut sealed = native::transform(&[1u8; 32], true).expect("seal");
    let last = sealed.len() - 1;
    sealed[last] ^= 0xff;
    assert_eq!(native::transform(&sealed, false), None);
    assert_eq!(native::transform(b"not sealed", false), None);
  }

  #[test]
  fn ignores_other_arguments() {
    assert_eq!(run_cli(&["app.exe".into()]), None);
    assert_eq!(run_cli(&["app.exe".into(), "--pos-print".into()]), None);
  }
}
