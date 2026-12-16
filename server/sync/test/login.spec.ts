// Logging in with what the password derives (never the password): a session
// that opens the user's spaces, gone when it runs out or on logout.
import { env, SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";

const base = "https://sync.example";
const login = (body: unknown) =>
  SELF.fetch(`${base}/v1/login`, { method: "POST", body: JSON.stringify(body), headers: { "Content-Type": "application/json" } });
const sha = async (text: string) =>
  Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text))))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");

describe("login", () => {
  it("the right password gives a session that opens her spaces", async () => {
    const res = await login({ user: "ana", auth: "auth-ana", device: "web" });
    expect(res.status).toBe(200);
    const body = (await res.json()) as { token: string; scopes: string[]; keys: Record<string, string>; expires: string };
    expect(body.scopes).toEqual(["eu", "dinzo"]);
    expect(body.keys).toEqual({ eu: "chave-embrulhada" });
    const days = (Date.parse(body.expires) - Date.now()) / 86400000;
    expect(days).toBeGreaterThan(29);
    expect(days).toBeLessThan(31);
    const files = await SELF.fetch(`${base}/v1/s/eu/files`, { headers: { Authorization: `Bearer ${body.token}` } });
    expect(files.status).toBe(200);
    const spaces = await SELF.fetch(`${base}/v1/spaces`, { headers: { Authorization: `Bearer ${body.token}` } });
    expect(await spaces.json()).toEqual({ spaces: ["eu"] });
  });

  it("a device keeps its session a year", async () => {
    const body = (await (await login({ user: "ana", auth: "auth-ana", device: "app" })).json()) as { expires: string };
    expect((Date.parse(body.expires) - Date.now()) / 86400000).toBeGreaterThan(360);
  });

  it("wrong password and unknown user say the same", async () => {
    const wrong = await login({ user: "ana", auth: "outra", device: "web" });
    const unknown = await login({ user: "ninguem", auth: "auth-ana", device: "web" });
    expect(wrong.status).toBe(401);
    expect(unknown.status).toBe(401);
    expect(await wrong.json()).toEqual(await unknown.json());
  });

  it("a session that ran out opens nothing", async () => {
    const token = "sessao-vencida";
    await env.FILES.put(`_sessions/${await sha(token)}`, JSON.stringify({ user: "ana", scopes: ["eu"], exp: Date.now() - 1000 }));
    const res = await SELF.fetch(`${base}/v1/s/eu/files`, { headers: { Authorization: `Bearer ${token}` } });
    expect(res.status).toBe(401);
  });

  it("logout ends the session", async () => {
    const { token } = (await (await login({ user: "ana", auth: "auth-ana", device: "web" })).json()) as { token: string };
    const out = await SELF.fetch(`${base}/v1/logout`, { method: "POST", headers: { Authorization: `Bearer ${token}` } });
    expect(out.status).toBe(204);
    const res = await SELF.fetch(`${base}/v1/s/eu/files`, { headers: { Authorization: `Bearer ${token}` } });
    expect(res.status).toBe(401);
  });

  it("no space can read the sessions", async () => {
    const res = await SELF.fetch(`${base}/v1/s/_sessions/files`, { headers: { Authorization: "Bearer tok-a" } });
    expect(res.status).toBe(400);
  });

  it("a session follows the users as they are now", async () => {
    const put = async (token: string, session: object) =>
      env.FILES.put(`_sessions/${await sha(token)}`, JSON.stringify(session));
    const tag = (await sha("auth-ana")).slice(0, 16);
    const later = Date.now() + 86400000;
    // A user no longer there, a password changed since, a scope taken away.
    await put("de-quem-saiu", { user: "beto", scopes: ["eu"], exp: later, tag });
    await put("senha-trocada", { user: "ana", scopes: ["eu"], exp: later, tag: "0000000000000000" });
    await put("escopo-a-mais", { user: "ana", scopes: ["eu", "outra"], exp: later, tag });
    const spaces = (token: string) => SELF.fetch(`${base}/v1/spaces`, { headers: { Authorization: `Bearer ${token}` } });
    expect((await spaces("de-quem-saiu")).status).toBe(401);
    expect((await spaces("senha-trocada")).status).toBe(401);
    expect(await (await spaces("escopo-a-mais")).json()).toEqual({ spaces: ["eu"] });
  });
});
