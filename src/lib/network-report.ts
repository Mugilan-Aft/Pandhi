import type { NetworkCause } from "@/lib/auth/resilience";
import type {
  HostResult,
  HostRole,
  NetworkDiagnosis,
} from "@/lib/network-self-test";

/** What the connection screen shows and copies. No secrets: see the test. */

export const ROLE_LABEL: Record<HostRole, string> = {
  database: "Database",
  auth: "Sign-in",
  data_api: "Menu and bills",
  realtime: "Live updates",
  storage: "Photos",
};

const RESULT_LABEL: Record<NetworkCause, string> = {
  ok: "Working",
  dns: "Name not found (DNS)",
  tcp_443: "Blocked (port 443)",
  tcp_5432: "Blocked (port 5432)",
  tls: "Secure connection interrupted",
};

const ADVICE: Record<NetworkCause, string> = {
  ok: "This PC can reach every service it needs.",
  dns: "This PC cannot look up the server names. Check the internet connection, then the router's DNS settings.",
  tcp_443:
    "This network blocks secure web connections. Check the firewall, or try another network.",
  tcp_5432:
    "This network blocks the database port. Ask for outgoing TCP port 5432 to be allowed, or try another network.",
  tls: "Something on this PC or network is intercepting secure connections. Check the antivirus and firewall settings, and the PC's date and time.",
};

export function resultText(result: HostResult): string {
  return result.result === "ok" && result.viaDoh
    ? "Working (this network's DNS is wrong, so a secure DNS is used)"
    : RESULT_LABEL[result.result];
}

export function adviceFor(cause: NetworkCause): string {
  return ADVICE[cause];
}

/** Plain text to send to support: hosts, ports and error codes only. */
export function reportText(
  diagnosis: NetworkDiagnosis | null,
  version: string,
): string {
  const lines = [`Annamithra POS ${version} connection report`];
  if (!diagnosis) {
    return [...lines, "No result yet."].join("\n");
  }
  lines.push(`Checked: ${diagnosis.checkedAt}`, `Result: ${diagnosis.cause}`);
  for (const r of diagnosis.results) {
    lines.push(
      `${r.role}: ${r.result}${r.code ? ` (${r.code})` : ""}${
        r.viaDoh ? " via DNS-over-HTTPS" : ""
      } ${r.host}:${r.port} ${r.ms} ms`,
    );
  }
  return lines.join("\n");
}
