// The relay: the Worker calls the public APIs (with the keys it keeps) and
// gives back only the answer; never to a host outside its list.
import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";

const base = "https://sync.example";
const get = (path: string, token = "tok-a", headers: Record<string, string> = {}) =>
  SELF.fetch(`${base}${path}`, { headers: { Authorization: `Bearer ${token}`, ...headers } });

describe("relay", () => {
  it("brapi gets the server's key, not the client's", async () => {
    const res = await get("/v1/ext/brapi.dev/api/quote/PETR4?range=1d", "tok-a", { "X-Brapi": "x" });
    expect(res.status).toBe(200);
    const echo = (await res.json()) as { url: string; authorization: string };
    expect(echo.url).toBe("https://brapi.dev/api/quote/PETR4?range=1d");
    expect(echo.authorization).toBe("Bearer brapi-do-servidor");
  });

  it("the SEC gets the contact it asks for", async () => {
    const echo = (await (await get("/v1/ext/www.sec.gov/files/company_tickers.json")).json()) as { userAgent: string; authorization: string | null };
    expect(echo.userAgent).toBe("AUPP contato@exemplo.invalid");
    expect(echo.authorization).toBeNull();
  });

  it("a host outside the list is not called", async () => {
    expect((await get("/v1/ext/evil.example/x")).status).toBe(404);
    expect((await get("/v1/ext/brapi.dev@evil.example/x")).status).toBe(404);
    expect((await get("/v1/ext/brapi.dev/../x")).status).toBe(404);
  });

  it("needs a token", async () => {
    expect((await SELF.fetch(`${base}/v1/ext/brapi.dev/api/quote/PETR4`)).status).toBe(401);
  });
});
