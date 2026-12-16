// The Dinzo bridge: the Dinzo key lives only here; a device with the
// "dinzo" scope calls the Dinzo through it. Made-up tokens and key.
import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";

const call = (path: string, token: string, init: RequestInit = {}) =>
  SELF.fetch(`https://sync.example${path}`, {
    ...init,
    headers: { Authorization: `Bearer ${token}`, ...(init.headers ?? {}) },
  });

describe("dinzo bridge", () => {
  it("forwards with the server's key, never the device token", async () => {
    const res = await call("/v1/dinzo/v1/accounts?x=1", "tok-d");
    expect(res.status).toBe(200);
    const echo = (await res.json()) as { url: string; authorization: string };
    expect(echo.url).toBe("https://api.dinzo.com.br/v1/accounts?x=1");
    expect(echo.authorization).toBe("Bearer dz_live_servidor");
  });

  it("passes method and body, and the rate limit headers back", async () => {
    const res = await call("/v1/dinzo/v1/transactions/abc", "tok-d", {
      method: "PATCH",
      body: JSON.stringify({ description: "x" }),
      headers: { "Content-Type": "application/json" },
    });
    const echo = (await res.json()) as { method: string; body: string };
    expect(echo.method).toBe("PATCH");
    expect(echo.body).toBe('{"description":"x"}');
    expect(res.headers.get("RateLimit")).toBe("limit=120, remaining=119");
    expect(res.headers.get("Retry-After")).toBe("7");
  });

  it("the MCP endpoint too", async () => {
    const res = await call("/v1/dinzo/mcp", "tok-d", { method: "POST", body: "{}" });
    expect(((await res.json()) as { url: string }).url).toBe("https://api.dinzo.com.br/mcp");
  });

  it("needs the dinzo scope", async () => {
    const res = await call("/v1/dinzo/v1/accounts", "tok-a");
    expect(res.status).toBe(403);
  });

  it("only Dinzo paths", async () => {
    expect((await call("/v1/dinzo/admin", "tok-d")).status).toBe(404);
    expect((await call("/v1/dinzo/", "tok-d")).status).toBe(404);
  });

  it("dinzo is not a space", async () => {
    const res = await call("/v1/s/dinzo/files", "tok-d");
    expect(res.status).toBe(403);
  });
});
