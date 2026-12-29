//! Raw ESC/POS spooling to a Windows printer, run as a helper mode of the
//! shell's own .exe (docs/desktop-printing.md):
//!
//!   annamithra-pos.exe --pos-printers          -> JSON list of printers
//!   annamithra-pos.exe --pos-print [<name>]    -> RAW bytes on stdin, JSON result
//!   annamithra-pos.exe --pos-print-exact <name> -> the same, but only on that printer
//!
//! The local server builds every byte; this only writes them verbatim with
//! OpenPrinterW / StartDocPrinterW (RAW) / WritePrinter. No window, no
//! listener, no privilege beyond what any local user process has.

use std::io::{Read, Write};

use serde::Serialize;

/// Same cap as the route's slip (plus rasters): far above any real bill.
pub const MAX_JOB_BYTES: usize = 1024 * 1024;
pub const DOC_NAME: &str = "POS Bill";

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PrinterInfo {
  pub name: String,
  pub port: String,
  pub driver: String,
  pub is_default: bool,
  pub is_roll: bool,
}

impl PrinterInfo {
  pub fn new(name: &str, port: &str, driver: &str, is_default: bool) -> Self {
    let mut info = PrinterInfo {
      name: name.to_string(),
      port: port.to_string(),
      driver: driver.to_string(),
      is_default,
      is_roll: false,
    };
    info.is_roll = is_roll_printer(&info);
    info
  }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PrintError {
  /// No printer chosen and no Windows default (or none installed).
  NoPrinter,
  /// The named printer is not installed, and no other may be used.
  Missing(String),
  /// A PDF/XPS/OneNote/Fax printer: it would make a file, not a bill.
  NotRoll(String),
  /// A spooler call failed; `code` is the Windows error.
  SpoolFailed {
    printer: String,
    step: &'static str,
    code: u32,
  },
  /// stdin was empty or over MAX_JOB_BYTES.
  BadInput(&'static str),
}

impl PrintError {
  pub fn code(&self) -> &'static str {
    match self {
      PrintError::NoPrinter => "NO_PRINTER",
      PrintError::Missing(_) => "PRINTER_MISSING",
      PrintError::NotRoll(_) => "NOT_ROLL",
      PrintError::SpoolFailed { .. } => "SPOOL_FAILED",
      PrintError::BadInput(_) => "BAD_INPUT",
    }
  }
}

const VIRTUAL_PORTS: &[&str] = &["portprompt:", "nul:", "shrfax:"];
const VIRTUAL_NAMES: &[&str] = &["pdf", "xps", "onenote", "fax"];

/// False for printers that write files or faxes instead of paper.
pub fn is_roll_printer(printer: &PrinterInfo) -> bool {
  let port = printer.port.trim().to_ascii_lowercase();
  if VIRTUAL_PORTS.contains(&port.as_str()) {
    return false;
  }
  let text = format!("{} {}", printer.name, printer.driver).to_ascii_lowercase();
  !VIRTUAL_NAMES.iter().any(|word| text.contains(word))
}

/// The chosen printer when it is installed, else the Windows default.
/// Returns the target and whether it fell back from a missing choice.
pub fn choose_target(
  chosen: Option<&str>,
  printers: &[PrinterInfo],
) -> Result<(PrinterInfo, bool), PrintError> {
  let chosen = chosen.map(str::trim).filter(|name| !name.is_empty());
  let picked = chosen.and_then(|name| {
    printers
      .iter()
      .find(|p| p.name.eq_ignore_ascii_case(name))
      .cloned()
  });
  let (target, fell_back) = match picked {
    Some(printer) => (printer, false),
    None => match printers.iter().find(|p| p.is_default) {
      Some(printer) => (printer.clone(), chosen.is_some()),
      None => return Err(PrintError::NoPrinter),
    },
  };
  if !target.is_roll {
    return Err(PrintError::NotRoll(target.name));
  }
  Ok((target, fell_back))
}

/// The named printer or an error: a KOT must not come out somewhere else.
pub fn choose_exact(
  name: Option<&str>,
  printers: &[PrinterInfo],
) -> Result<PrinterInfo, PrintError> {
  let name = name.map(str::trim).unwrap_or_default();
  if name.is_empty() {
    return Err(PrintError::NoPrinter);
  }
  let found = printers
    .iter()
    .find(|p| p.name.eq_ignore_ascii_case(name))
    .cloned()
    .ok_or_else(|| PrintError::Missing(name.to_string()))?;
  if found.is_roll {
    Ok(found)
  } else {
    Err(PrintError::NotRoll(found.name))
  }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PrintOk<'a> {
  ok: bool,
  printer: &'a str,
  bytes: usize,
  fell_back: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PrintFail<'a> {
  ok: bool,
  code: &'a str,
  #[serde(skip_serializing_if = "Option::is_none")]
  printer: Option<&'a str>,
  #[serde(skip_serializing_if = "Option::is_none")]
  step: Option<&'a str>,
  #[serde(skip_serializing_if = "Option::is_none")]
  win_error: Option<u32>,
  #[serde(skip_serializing_if = "Option::is_none")]
  detail: Option<&'a str>,
}

pub fn failure_json(error: &PrintError) -> String {
  let fail = match error {
    PrintError::NoPrinter => PrintFail {
      ok: false,
      code: error.code(),
      printer: None,
      step: None,
      win_error: None,
      detail: None,
    },
    PrintError::Missing(name) | PrintError::NotRoll(name) => PrintFail {
      ok: false,
      code: error.code(),
      printer: Some(name),
      step: None,
      win_error: None,
      detail: None,
    },
    PrintError::SpoolFailed {
      printer,
      step,
      code,
    } => PrintFail {
      ok: false,
      code: error.code(),
      printer: Some(printer),
      step: Some(step),
      win_error: Some(*code),
      detail: None,
    },
    PrintError::BadInput(detail) => PrintFail {
      ok: false,
      code: error.code(),
      printer: None,
      step: None,
      win_error: None,
      detail: Some(detail),
    },
  };
  serde_json::to_string(&fail).unwrap_or_else(|_| "{\"ok\":false}".into())
}

fn read_job(input: &mut impl Read) -> Result<Vec<u8>, PrintError> {
  let mut bytes = Vec::new();
  input
    .take(MAX_JOB_BYTES as u64 + 1)
    .read_to_end(&mut bytes)
    .map_err(|_| PrintError::BadInput("stdin could not be read"))?;
  if bytes.is_empty() {
    return Err(PrintError::BadInput("no bytes to print"));
  }
  if bytes.len() > MAX_JOB_BYTES {
    return Err(PrintError::BadInput("job too large"));
  }
  Ok(bytes)
}

/// The helper modes. None when `args` are not a helper call (start the app).
pub fn run_cli(args: &[String]) -> Option<i32> {
  let mode = args.get(1)?.as_str();
  let mut out = std::io::stdout();
  match mode {
    "--pos-printers" => {
      let line = match native::list_printers() {
        Ok(list) => serde_json::to_string(&list).unwrap_or_else(|_| "[]".into()),
        Err(error) => failure_json(&error),
      };
      let _ = writeln!(out, "{line}");
      Some(0)
    }
    "--pos-print" | "--pos-print-exact" => {
      let chosen = args.get(2).map(String::as_str);
      let result = read_job(&mut std::io::stdin()).and_then(|bytes| {
        let printers = native::list_printers()?;
        let (target, fell_back) = if mode == "--pos-print-exact" {
          (choose_exact(chosen, &printers)?, false)
        } else {
          choose_target(chosen, &printers)?
        };
        native::spool_raw(&target.name, &bytes)?;
        Ok((target, fell_back, bytes.len()))
      });
      let (line, code) = match result {
        Ok((target, fell_back, bytes)) => (
          serde_json::to_string(&PrintOk {
            ok: true,
            printer: &target.name,
            bytes,
            fell_back,
          })
          .unwrap_or_default(),
          0,
        ),
        Err(error) => (failure_json(&error), 1),
      };
      let _ = writeln!(out, "{line}");
      Some(code)
    }
    _ => None,
  }
}

#[cfg(windows)]
mod native {
  use super::{PrintError, PrinterInfo, DOC_NAME};
  use std::ptr::{null, null_mut};
  use windows_sys::core::PWSTR;
  use windows_sys::Win32::Foundation::GetLastError;
  use windows_sys::Win32::Graphics::Printing::{
    ClosePrinter, EndDocPrinter, EndPagePrinter, EnumPrintersW, GetDefaultPrinterW, OpenPrinterW,
    StartDocPrinterW, StartPagePrinter, WritePrinter, DOC_INFO_1W, PRINTER_ENUM_CONNECTIONS,
    PRINTER_ENUM_LOCAL, PRINTER_HANDLE, PRINTER_INFO_2W,
  };

  fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16().chain(std::iter::once(0)).collect()
  }

  /// # Safety
  /// `ptr` is null or a NUL-terminated UTF-16 string.
  unsafe fn from_wide(ptr: PWSTR) -> String {
    if ptr.is_null() {
      return String::new();
    }
    let mut len = 0;
    while *ptr.add(len) != 0 {
      len += 1;
    }
    String::from_utf16_lossy(std::slice::from_raw_parts(ptr, len))
  }

  fn default_printer() -> Option<String> {
    let mut size = 0u32;
    unsafe {
      GetDefaultPrinterW(null_mut(), &mut size);
      if size == 0 {
        return None;
      }
      let mut buffer = vec![0u16; size as usize];
      if GetDefaultPrinterW(buffer.as_mut_ptr(), &mut size) == 0 {
        return None;
      }
      Some(from_wide(buffer.as_mut_ptr()))
    }
  }

  pub fn list_printers() -> Result<Vec<PrinterInfo>, PrintError> {
    let default = default_printer();
    let flags = PRINTER_ENUM_LOCAL | PRINTER_ENUM_CONNECTIONS;
    let mut needed = 0u32;
    let mut count = 0u32;
    unsafe {
      EnumPrintersW(flags, null(), 2, null_mut(), 0, &mut needed, &mut count);
      if needed == 0 {
        return Ok(Vec::new());
      }
      // u64 storage keeps the PRINTER_INFO_2W array pointer-aligned.
      let mut buffer = vec![0u64; (needed as usize).div_ceil(8)];
      if EnumPrintersW(
        flags,
        null(),
        2,
        buffer.as_mut_ptr().cast(),
        needed,
        &mut needed,
        &mut count,
      ) == 0
      {
        return Err(PrintError::SpoolFailed {
          printer: String::new(),
          step: "EnumPrinters",
          code: GetLastError(),
        });
      }
      let infos =
        std::slice::from_raw_parts(buffer.as_ptr().cast::<PRINTER_INFO_2W>(), count as usize);
      Ok(
        infos
          .iter()
          .map(|info| {
            let name = from_wide(info.pPrinterName);
            let is_default = default.as_deref() == Some(name.as_str());
            PrinterInfo::new(
              &name,
              &from_wide(info.pPortName),
              &from_wide(info.pDriverName),
              is_default,
            )
          })
          .collect(),
      )
    }
  }

  pub fn spool_raw(printer: &str, bytes: &[u8]) -> Result<(), PrintError> {
    let fail = |step: &'static str| PrintError::SpoolFailed {
      printer: printer.to_string(),
      step,
      code: unsafe { GetLastError() },
    };
    let name = wide(printer);
    let mut doc_name = wide(DOC_NAME);
    let mut datatype = wide("RAW");
    let mut handle = PRINTER_HANDLE::default();
    unsafe {
      if OpenPrinterW(name.as_ptr(), &mut handle, null()) == 0 {
        return Err(fail("OpenPrinter"));
      }
      let doc = DOC_INFO_1W {
        pDocName: doc_name.as_mut_ptr(),
        pOutputFile: null_mut(),
        pDatatype: datatype.as_mut_ptr(),
      };
      let result = (|| {
        if StartDocPrinterW(handle, 1, &doc) == 0 {
          return Err(fail("StartDocPrinter"));
        }
        let written = (|| {
          if StartPagePrinter(handle) == 0 {
            return Err(fail("StartPagePrinter"));
          }
          let mut written = 0u32;
          let ok = WritePrinter(
            handle,
            bytes.as_ptr().cast(),
            bytes.len() as u32,
            &mut written,
          );
          let outcome = if ok == 0 {
            Err(fail("WritePrinter"))
          } else if written as usize != bytes.len() {
            Err(PrintError::SpoolFailed {
              printer: printer.to_string(),
              step: "WritePrinter (short write)",
              code: 0,
            })
          } else {
            Ok(())
          };
          EndPagePrinter(handle);
          outcome
        })();
        EndDocPrinter(handle);
        written
      })();
      ClosePrinter(handle);
      result
    }
  }
}

#[cfg(not(windows))]
mod native {
  use super::{PrintError, PrinterInfo};

  pub fn list_printers() -> Result<Vec<PrinterInfo>, PrintError> {
    Ok(Vec::new())
  }

  pub fn spool_raw(_printer: &str, _bytes: &[u8]) -> Result<(), PrintError> {
    Err(PrintError::NoPrinter)
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  fn installed() -> Vec<PrinterInfo> {
    vec![
      PrinterInfo::new("Microsoft Print to PDF", "PORTPROMPT:", "Microsoft Print To PDF", false),
      PrinterInfo::new("PSF-307", "USB001", "POS80ENG", true),
      PrinterInfo::new("Kitchen 80", "USB002", "POS80ENG", false),
      PrinterInfo::new("Send To OneNote 2013", "nul:", "Send to Microsoft OneNote 15 Driver", false),
      PrinterInfo::new("Fax", "SHRFAX:", "Microsoft Shared Fax Driver", false),
      PrinterInfo::new("Microsoft XPS Document Writer", "PORTPROMPT:", "Microsoft XPS Document Writer v4", false),
    ]
  }

  #[test]
  fn tells_roll_printers_from_file_printers() {
    let printers = installed();
    let roll: Vec<&str> = printers
      .iter()
      .filter(|p| p.is_roll)
      .map(|p| p.name.as_str())
      .collect();
    assert_eq!(roll, vec!["PSF-307", "Kitchen 80"]);
    assert!(!is_roll_printer(&PrinterInfo::new("Bills", "nul:", "Generic", false)));
    assert!(!is_roll_printer(&PrinterInfo::new("Office", "IP_10.0.0.9", "HP XPS Class", false)));
  }

  #[test]
  fn prints_to_the_chosen_printer_when_installed() {
    let (target, fell_back) = choose_target(Some("kitchen 80"), &installed()).unwrap();
    assert_eq!(target.name, "Kitchen 80");
    assert!(!fell_back);
  }

  #[test]
  fn falls_back_to_the_default_when_unset_or_missing() {
    let (target, fell_back) = choose_target(None, &installed()).unwrap();
    assert_eq!((target.name.as_str(), fell_back), ("PSF-307", false));
    let (target, fell_back) = choose_target(Some("  "), &installed()).unwrap();
    assert_eq!((target.name.as_str(), fell_back), ("PSF-307", false));
    let (target, fell_back) = choose_target(Some("Old Printer"), &installed()).unwrap();
    assert_eq!((target.name.as_str(), fell_back), ("PSF-307", true));
  }

  #[test]
  fn refuses_file_printers_and_no_printer() {
    assert_eq!(
      choose_target(Some("Microsoft Print to PDF"), &installed()),
      Err(PrintError::NotRoll("Microsoft Print to PDF".into()))
    );
    let pdf_default = vec![PrinterInfo::new(
      "Microsoft Print to PDF",
      "PORTPROMPT:",
      "Microsoft Print To PDF",
      true,
    )];
    assert_eq!(
      choose_target(None, &pdf_default).unwrap_err().code(),
      "NOT_ROLL"
    );
    let no_default: Vec<PrinterInfo> =
      installed().into_iter().map(|p| PrinterInfo { is_default: false, ..p }).collect();
    assert_eq!(choose_target(None, &no_default), Err(PrintError::NoPrinter));
    assert_eq!(choose_target(Some("Old"), &[]), Err(PrintError::NoPrinter));
  }

  #[test]
  fn exact_mode_never_uses_another_printer() {
    assert_eq!(choose_exact(Some("kitchen 80"), &installed()).unwrap().name, "Kitchen 80");
    assert_eq!(
      choose_exact(Some("Old Kitchen"), &installed()),
      Err(PrintError::Missing("Old Kitchen".into()))
    );
    assert_eq!(choose_exact(Some("Fax"), &installed()), Err(PrintError::NotRoll("Fax".into())));
    assert_eq!(choose_exact(None, &installed()), Err(PrintError::NoPrinter));
    assert_eq!(
      failure_json(&PrintError::Missing("Kitchen".into())),
      r#"{"ok":false,"code":"PRINTER_MISSING","printer":"Kitchen"}"#
    );
  }

  #[test]
  fn failure_json_names_the_code_and_windows_error() {
    let json = failure_json(&PrintError::SpoolFailed {
      printer: "PSF-307".into(),
      step: "WritePrinter",
      code: 1722,
    });
    assert_eq!(
      json,
      r#"{"ok":false,"code":"SPOOL_FAILED","printer":"PSF-307","step":"WritePrinter","winError":1722}"#
    );
    assert_eq!(failure_json(&PrintError::NoPrinter), r#"{"ok":false,"code":"NO_PRINTER"}"#);
  }

  #[test]
  fn reads_jobs_within_the_cap() {
    assert_eq!(read_job(&mut &[0x1b_u8, 0x40][..]), Ok(vec![0x1b, 0x40]));
    assert_eq!(read_job(&mut &[][..]), Err(PrintError::BadInput("no bytes to print")));
    let big = vec![0u8; MAX_JOB_BYTES + 1];
    assert_eq!(read_job(&mut &big[..]), Err(PrintError::BadInput("job too large")));
  }

  #[test]
  fn ignores_ordinary_arguments() {
    assert_eq!(run_cli(&["app.exe".into()]), None);
    assert_eq!(run_cli(&["app.exe".into(), "--other".into()]), None);
  }
}
