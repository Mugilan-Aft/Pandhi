import "server-only";

import { spawn } from "node:child_process";
import net from "node:net";

/**
 * Whether a network printer is really there. Windows accepts jobs for a
 * printer that is switched off, so the till asks the printer itself, on the
 * address in its Windows "Standard TCP/IP" port.
 */

const PORTS_KEY =
  "HKLM\\SYSTEM\\CurrentControlSet\\Control\\Print\\Monitors\\Standard TCP/IP Port\\Ports";

export type PrinterAddress = { host: string; port: number };

/** Reads `reg query` output for one port: HostName or IPAddress, PortNumber. */
export function parsePortRegistry(text: string): PrinterAddress | null {
  const value = (name: string) =>
    // Spaces only: an empty value must not run on into the next line.
    new RegExp(`^ *${name} +REG_\\w+ +(\\S.*?) *\\r?$`, "im").exec(text)?.[1] ??
    "";
  const host = value("HostName") || value("IPAddress");
  const port = Number.parseInt(value("PortNumber"), 16);
  return host && /^[A-Za-z0-9.:_-]+$/.test(host)
    ? { host, port: port > 0 && port < 65_536 ? port : 9100 }
    : null;
}

function query(portName: string): Promise<string> {
  return new Promise((resolve) => {
    const child = spawn("reg.exe", ["query", `${PORTS_KEY}\\${portName}`], {
      windowsHide: true,
      stdio: ["ignore", "pipe", "ignore"],
      timeout: 5000,
    });
    let out = "";
    child.stdout.on("data", (chunk: Buffer) => {
      out += chunk.toString("utf8");
    });
    child.on("error", () => resolve(""));
    child.on("close", () => resolve(out));
  });
}

/** The printer's network address, or null (USB, or a port with no address). */
export async function printerAddress(
  portName: string,
): Promise<PrinterAddress | null> {
  if (process.platform !== "win32" || /^(USB|LPT|COM)\d+:?$/i.test(portName)) {
    return null;
  }
  return parsePortRegistry(await query(portName));
}

export function answers(
  { host, port }: PrinterAddress,
  timeoutMs = 2000,
): Promise<boolean> {
  return new Promise((resolve) => {
    const socket = net.connect({ host, port });
    const done = (ok: boolean) => {
      socket.destroy();
      resolve(ok);
    };
    socket.setTimeout(timeoutMs, () => done(false));
    socket.once("connect", () => done(true));
    socket.once("error", () => done(false));
  });
}
