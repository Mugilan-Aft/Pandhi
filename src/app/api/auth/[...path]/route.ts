import { getAuth } from "@/lib/auth/neon";

type Params = { params: Promise<{ path: string[] }> };

// Proxies the browser's auth calls (session, token, sign-out) to Neon Auth
// with the app's cookies. Sign-up stays disabled on the Neon Auth side.
export function GET(request: Request, context: Params) {
  return getAuth().handler().GET(request, context);
}

export function POST(request: Request, context: Params) {
  return getAuth().handler().POST(request, context);
}
