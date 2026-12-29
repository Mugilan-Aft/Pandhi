import net from "node:net";

import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

const { answers, parsePortRegistry, printerAddress } =
  await import("@/lib/pos/printer-reach");

describe("network printer", () => {
  it("reads the address from the Windows TCP/IP port", () => {
    const registry = (host: string, ip: string, port: string) =>
      [
        "",
        "HKEY_LOCAL_MACHINE\\SYSTEM\\...\\Ports\\IP_192.168.1.50",
        "    Protocol    REG_DWORD    0x1",
        `    HostName    REG_SZ    ${host}`,
        `    IPAddress    REG_SZ    ${ip}`,
        `    PortNumber    REG_DWORD    ${port}`,
      ].join("\r\n");
    expect(parsePortRegistry(registry("192.168.1.50", "", "0x238c"))).toEqual({
      host: "192.168.1.50",
      port: 9100,
    });
    expect(parsePortRegistry(registry("", "10.0.0.9", "0x238d"))).toEqual({
      host: "10.0.0.9",
      port: 9101,
    });
    expect(parsePortRegistry(registry("", "", "0x238c"))).toBeNull();
    expect(parsePortRegistry("ERROR: not found")).toBeNull();
  });

  it("has no address to check for a USB printer", async () => {
    expect(await printerAddress("USB001")).toBeNull();
  });

  it("tells a printer that answers from one that is off", async () => {
    const server = net.createServer((socket) => socket.end());
    await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
    const { port } = server.address() as net.AddressInfo;
    expect(await answers({ host: "127.0.0.1", port })).toBe(true);
    await new Promise((done) => server.close(done));
    expect(await answers({ host: "127.0.0.1", port }, 500)).toBe(false);
  });
});
