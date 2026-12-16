// The AUPP sync server. It keeps the files each device seals (AES-256-GCM
// with a key that never leaves the devices) in R2, one folder per space
// (person), and lets a device read and write only the spaces its token
// allows. It never sees a key, an amount or a name: only sealed bytes.

export interface Env {
  FILES: R2Bucket;
  /** JSON: { "<sha256 hex of a token>": ["<space>", ..., "dinzo"?] } */
  TOKENS: string;
  /** The Dinzo API key, for the bridge (tokens with the "dinzo" scope). */
  DINZO_KEY?: string;
  AUTH_FAILURES: RateLimit;
  /** The web app's files (build/web). */
  ASSETS: Fetcher;
  /** The host that serves the web app; elsewhere only the API answers. */
  WEB_HOST?: string;
  /** JSON: { "<user>": { auth: "<sha256 hex of what the password derives>",
   * scopes: [...], keys: { "<space>": "<space key wrapped by the password>" } } } */
  USERS?: string;
  /** Keys the relay puts in; never sent to an app. */
  BRAPI_TOKEN?: string;
  SEC_CONTACT?: string;
}

/** Sessions live here in R2; no space name can start with "_". */
const SESSIONS = "_sessions/";
const DAY_MS = 86400000;

type Session = { user: string; scopes: string[]; exp: number };

async function sessionOf(token: string, env: Env): Promise<Session | null> {
  const object = await env.FILES.get(SESSIONS + (await sha256Hex(token)));
  if (!object) return null;
  try {
    const session = JSON.parse(await object.text()) as Session;
    return session.exp > Date.now() && Array.isArray(session.scopes) ? session : null;
  } catch {
    return null;
  }
}

/** Logging in: what the password derives (never the password) against the
 * stored hash; the same answer and work for a wrong password and an
 * unknown user. */
async function login(request: Request, env: Env): Promise<Response> {
  let body: { user?: unknown; auth?: unknown; device?: unknown };
  try {
    body = await request.json();
  } catch {
    return json(400, { error: "body" });
  }
  const user = typeof body.user === "string" ? body.user.trim().toLowerCase() : "";
  const auth = typeof body.auth === "string" ? body.auth : "";
  let users: Record<string, { auth?: string; scopes?: unknown; keys?: unknown }> = {};
  try {
    users = JSON.parse(env.USERS ?? "{}");
  } catch {
    users = {};
  }
  const entry = Object.prototype.hasOwnProperty.call(users, user) ? users[user] : undefined;
  const given = await sha256Hex(auth);
  const ok = sameText(entry?.auth ?? "0".repeat(64), given) && entry !== undefined && auth !== "";
  if (!ok) {
    const ip = request.headers.get("CF-Connecting-IP") ?? "unknown";
    const { success } = await env.AUTH_FAILURES.limit({ key: ip });
    return success ? denied(401) : json(429, { error: "slow down" });
  }
  const scopes = Array.isArray(entry.scopes) ? entry.scopes.filter((x): x is string => typeof x === "string") : [];
  const days = body.device === "app" ? 365 : 30;
  const exp = Date.now() + days * DAY_MS;
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  const token = btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  await env.FILES.put(SESSIONS + (await sha256Hex(token)), JSON.stringify({ user, scopes, exp }));
  return json(200, {
    token,
    scopes,
    keys: entry.keys && typeof entry.keys === "object" ? entry.keys : {},
    expires: new Date(exp).toISOString(),
  });
}

/** The public APIs the app uses, called here: in the browser they have no
 * CORS, and the keys never leave the Worker. Nothing outside this list. */
const RELAY_HOSTS = new Set([
  "brapi.dev",
  "query1.finance.yahoo.com",
  "query2.finance.yahoo.com",
  "api.coingecko.com",
  "api.kraken.com",
  "mempool.space",
  "api.bcb.gov.br",
  "olinda.bcb.gov.br",
  "dados.cvm.gov.br",
  "www.rad.cvm.gov.br",
  "www.sec.gov",
  "data.sec.gov",
  "api.openfigi.com",
]);

async function relay(request: Request, env: Env, rest: string[], search: string): Promise<Response> {
  const host = rest[0] ?? "";
  if (!RELAY_HOSTS.has(host) || !["GET", "POST"].includes(request.method)) {
    return json(404, { error: "not found" });
  }
  const target = new URL(`https://${host}/${rest.slice(1).join("/")}${search}`);
  if (target.hostname !== host) return json(404, { error: "not found" });
  const headers = new Headers({ "User-Agent": "AUPP" });
  for (const name of ["Accept", "Content-Type"]) {
    const value = request.headers.get(name);
    if (value) headers.set(name, value);
  }
  if (host === "brapi.dev" && env.BRAPI_TOKEN) headers.set("Authorization", `Bearer ${env.BRAPI_TOKEN}`);
  if (host.endsWith("sec.gov") && env.SEC_CONTACT) headers.set("User-Agent", env.SEC_CONTACT);
  const upstream = await fetch(target.toString(), {
    method: request.method,
    headers,
    body: request.method === "POST" ? await request.arrayBuffer() : undefined,
  });
  const out = new Headers({ "Cache-Control": "no-store" });
  for (const name of ["Content-Type", "Content-Length", "Last-Modified", "Retry-After"]) {
    const value = upstream.headers.get(name);
    if (value) out.set(name, value);
  }
  return new Response(upstream.body, { status: upstream.status, headers: out });
}

/** What every page of the app carries: no other site frames it, it talks
 * only to its own origin (and Google's fonts, which Flutter fetches for
 * glyphs it lacks), and it says nothing of where it came from. */
const PAGE_HEADERS: Record<string, string> = {
  "Content-Security-Policy": [
    "default-src 'self'",
    "script-src 'self' 'wasm-unsafe-eval'",
    "style-src 'self' 'unsafe-inline'",
    "img-src 'self' data: blob:",
    "font-src 'self' data: https://fonts.gstatic.com",
    "connect-src 'self' https://fonts.gstatic.com",
    "worker-src 'self' blob:",
    "frame-ancestors 'none'",
    "base-uri 'self'",
    "form-action 'none'",
  ].join("; "),
  "Referrer-Policy": "no-referrer",
  "X-Content-Type-Options": "nosniff",
  "Cross-Origin-Opener-Policy": "same-origin",
  "Permissions-Policy": "camera=(self), microphone=(), geolocation=()",
};

/** A file of the app, on the web host only, with [PAGE_HEADERS]. */
async function page(request: Request, env: Env, host: string): Promise<Response> {
  if (!env.WEB_HOST || host !== env.WEB_HOST || !["GET", "HEAD"].includes(request.method)) {
    return json(404, { error: "not found" });
  }
  const res = await env.ASSETS.fetch(request);
  const out = new Response(res.body, res);
  for (const [name, value] of Object.entries(PAGE_HEADERS)) out.headers.set(name, value);
  return out;
}

const NAME = /^[a-z0-9][a-z0-9._-]{0,80}$/;
const MAX_BODY = 50 * 1024 * 1024;

/** The scope that lets a token use the Dinzo bridge; never a space. */
const DINZO_SCOPE = "dinzo";

const json = (status: number, body: unknown, headers: HeadersInit = {}) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store", ...headers },
  });

const denied = (status: 401 | 403) => json(status, { error: "denied" });

async function sha256Hex(text: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** Equal in constant time: every token is compared, with no early exit. */
function sameText(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  if (x.length !== y.length) return false;
  return crypto.subtle.timingSafeEqual(x, y);
}

/** The scopes of the request's token, or null when it has none valid. */
async function scopesOf(request: Request, env: Env): Promise<string[] | null> {
  const header = request.headers.get("Authorization") ?? "";
  const match = /^Bearer (.+)$/.exec(header);
  if (!match) return null;
  const hash = await sha256Hex(match[1]);
  let tokens: Record<string, unknown>;
  try {
    tokens = JSON.parse(env.TOKENS ?? "{}");
  } catch {
    return null;
  }
  let found: string[] | null = null;
  for (const [known, scopes] of Object.entries(tokens)) {
    if (sameText(known, hash) && Array.isArray(scopes)) {
      found = scopes.filter((s): s is string => typeof s === "string");
    }
  }
  if (found) return found;
  // A session from logging in.
  return (await sessionOf(match[1], env))?.scopes ?? null;
}

/** A daily backup's day: `aupp_backup_YYYY-MM-DD_<device>.enc`. */
const BACKUP = /^aupp_backup_(\d{4}-\d{2}-\d{2})_[a-z0-9-]+\.enc$/;
const DAY = 86400000;

/** Days from today (UTC) to the backup's day; null for other files. */
function backupAge(name: string): number | null {
  const match = BACKUP.exec(name);
  if (!match) return null;
  const day = Date.parse(`${match[1]}T00:00:00Z`);
  if (Number.isNaN(day)) return null;
  return Math.floor((Date.now() - day) / DAY);
}

const stripQuotes = (etag: string) => etag.trim().replace(/^W\//, "").replace(/^"|"$/g, "");

async function files(request: Request, env: Env, space: string, rest: string[]): Promise<Response> {
  const prefix = `${space}/`;
  if (rest.length === 0) {
    if (request.method !== "GET") return json(405, { error: "method" });
    const files: { name: string; size: number; etag: string; uploaded: string }[] = [];
    let cursor: string | undefined;
    do {
      const page = await env.FILES.list({ prefix, cursor });
      for (const o of page.objects) {
        files.push({ name: o.key.slice(prefix.length), size: o.size, etag: o.httpEtag, uploaded: o.uploaded.toISOString() });
      }
      cursor = page.truncated ? page.cursor : undefined;
    } while (cursor);
    return json(200, { files });
  }
  if (rest.length !== 1) return json(400, { error: "name" });
  let name: string;
  try {
    name = decodeURIComponent(rest[0]);
  } catch {
    return json(400, { error: "name" });
  }
  if (!NAME.test(name)) return json(400, { error: "name" });
  const key = prefix + name;

  switch (request.method) {
    case "GET": {
      const object = await env.FILES.get(key);
      if (!object) return json(404, { error: "missing" });
      return new Response(object.body, {
        headers: { ETag: object.httpEtag, "Content-Type": "application/octet-stream", "Cache-Control": "no-store" },
      });
    }
    case "PUT": {
      // Only today's backup is written (a day of slack for time zones):
      // a stolen token cannot rewrite the history.
      const age = backupAge(name);
      if (age !== null && (age > 1 || age < -1)) return json(409, { error: "kept" });
      const ifMatch = request.headers.get("If-Match");
      const ifNoneMatch = request.headers.get("If-None-Match");
      if (!ifMatch && ifNoneMatch !== "*") return json(428, { error: "precondition required" });
      const length = Number(request.headers.get("Content-Length") ?? "0");
      if (length > MAX_BODY) return json(413, { error: "too large" });
      const body = await request.arrayBuffer();
      if (body.byteLength > MAX_BODY) return json(413, { error: "too large" });
      const onlyIf = ifMatch
        ? { etagMatches: stripQuotes(ifMatch) }
        : new Headers({ "If-None-Match": "*" });
      const written = await env.FILES.put(key, body, { onlyIf });
      if (!written) return json(412, { error: "changed" });
      return json(200, { etag: written.httpEtag }, { ETag: written.httpEtag });
    }
    case "DELETE": {
      // Backups go only after 90 days, as the app prunes them.
      const age = backupAge(name);
      if (age !== null && age <= 90) return json(409, { error: "kept" });
      await env.FILES.delete(key);
      return new Response(null, { status: 204 });
    }
    default:
      return json(405, { error: "method" });
  }
}

const DINZO = "https://api.dinzo.com.br";

/** The Dinzo, called with the server's key. Only its API paths. */
async function dinzo(request: Request, env: Env, rest: string[], search: string): Promise<Response> {
  const path = rest.join("/");
  if (!(path === "mcp" || (rest[0] === "v1" && rest.length > 1))) return json(404, { error: "not found" });
  if (!env.DINZO_KEY) return json(503, { error: "unavailable" });
  const headers = new Headers({ Authorization: `Bearer ${env.DINZO_KEY}` });
  for (const name of ["Content-Type", "Accept"]) {
    const value = request.headers.get(name);
    if (value) headers.set(name, value);
  }
  const hasBody = !["GET", "HEAD"].includes(request.method);
  const upstream = await fetch(`${DINZO}/${path}${search}`, {
    method: request.method,
    headers,
    body: hasBody ? await request.arrayBuffer() : undefined,
  });
  const out = new Headers({ "Cache-Control": "no-store" });
  for (const name of ["Content-Type", "Retry-After", "RateLimit", "RateLimit-Policy"]) {
    const value = upstream.headers.get(name);
    if (value) out.set(name, value);
  }
  return new Response(upstream.body, { status: upstream.status, headers: out });
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    const parts = url.pathname.split("/").filter((p) => p !== "");

    if (request.method === "GET" && url.pathname === "/v1/health") return json(200, { ok: true });
    if (parts[0] !== "v1") return page(request, env, url.hostname);
    if (request.method === "POST" && url.pathname === "/v1/login") return login(request, env);

    const scopes = await scopesOf(request, env);
    if (!scopes) {
      const ip = request.headers.get("CF-Connecting-IP") ?? "unknown";
      const { success } = await env.AUTH_FAILURES.limit({ key: ip });
      return success ? denied(401) : json(429, { error: "slow down" });
    }

    if (parts[0] !== "v1") return json(404, { error: "not found" });

    if (parts[1] === "spaces" && parts.length === 2 && request.method === "GET") {
      return json(200, { spaces: scopes.filter((s) => s !== DINZO_SCOPE) });
    }

    if (parts[1] === "logout" && parts.length === 2 && request.method === "POST") {
      const token = /^Bearer (.+)$/.exec(request.headers.get("Authorization") ?? "")?.[1];
      if (token) await env.FILES.delete(SESSIONS + (await sha256Hex(token)));
      return new Response(null, { status: 204 });
    }

    if (parts[1] === "ext") return relay(request, env, parts.slice(2), url.search);

    if (parts[1] === "dinzo") {
      if (!scopes.includes(DINZO_SCOPE)) return denied(403);
      return dinzo(request, env, parts.slice(2), url.search);
    }

    if (parts[1] === "s" && parts[3] === "files") {
      const space = parts[2] ?? "";
      if (!NAME.test(space)) return json(400, { error: "name" });
      if (space === DINZO_SCOPE || !scopes.includes(space)) return denied(403);
      return files(request, env, space, parts.slice(4));
    }

    return json(404, { error: "not found" });
  },
} satisfies ExportedHandler<Env>;
