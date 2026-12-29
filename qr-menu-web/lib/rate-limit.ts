const hits = new Map<string, number[]>();
const windowMs = 10 * 60 * 1000;
const orderLimit = 8;
const serviceLimit = 8;

function allow(key: string, limit: number): boolean {
  const now = Date.now();
  const recent = (hits.get(key) ?? []).filter((at) => now - at < windowMs);
  if (recent.length >= limit) {
    hits.set(key, recent);
    return false;
  }
  recent.push(now);
  hits.set(key, recent);
  return true;
}

/** Eight order attempts per table or IP in ten minutes, on this server. */
export function allowOrder(key: string): boolean {
  return allow(key, orderLimit);
}

/** Eight bill-request / call-staff attempts per table or IP in ten minutes. */
export function allowServiceRequest(key: string): boolean {
  return allow(`svc:${key}`, serviceLimit);
}
