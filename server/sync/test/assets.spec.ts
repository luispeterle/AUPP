// The web app is served by the same Worker, on the web host only, with
// headers that keep other sites from framing it or reading from it.
import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";

const web = "https://app.example";
const sync = "https://sync.example";

describe("web app", () => {
  it("pages carry the security headers", async () => {
    const res = await SELF.fetch(`${web}/`);
    expect(res.status).toBe(200);
    expect(await res.text()).toContain("AUPP");
    const csp = res.headers.get("Content-Security-Policy") ?? "";
    expect(csp).toContain("frame-ancestors 'none'");
    expect(csp).toContain("connect-src 'self'");
    expect(csp).toContain("'wasm-unsafe-eval'");
    expect(res.headers.get("Referrer-Policy")).toBe("no-referrer");
    expect(res.headers.get("X-Content-Type-Options")).toBe("nosniff");
    expect(res.headers.get("Access-Control-Allow-Origin")).toBeNull();
  });

  it("the API still needs a token on the web host", async () => {
    const res = await SELF.fetch(`${web}/v1/s/eu/files`);
    expect(res.status).toBe(401);
  });

  it("the sync host serves no app", async () => {
    const res = await SELF.fetch(`${sync}/`);
    expect(res.status).toBe(404);
  });

  it("an unknown path on the web host is the app (it routes itself)", async () => {
    const res = await SELF.fetch(`${web}/configuracoes`);
    expect(res.status).toBe(200);
    expect(res.headers.get("Content-Security-Policy")).toContain("frame-ancestors 'none'");
  });
});
