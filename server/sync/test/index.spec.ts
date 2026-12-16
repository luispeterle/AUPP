// The sync server: sealed files per space, conditional writes, and nothing
// for whoever has no token. Made-up tokens and content.
import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";

const base = "https://sync.example";
const auth = (token: string) => ({ Authorization: `Bearer ${token}` });
const url = (path: string) => `${base}${path}`;

async function put(path: string, body: string, headers: Record<string, string>, token = "tok-a") {
  return SELF.fetch(url(path), { method: "PUT", body, headers: { ...auth(token), ...headers } });
}

describe("sync server", () => {
  it("health needs no token", async () => {
    const res = await SELF.fetch(url("/v1/health"));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: true });
  });

  it("wrong token is 401, other space is 403, both say nothing", async () => {
    const wrong = await SELF.fetch(url("/v1/s/eu/files"), { headers: auth("nope") });
    expect(wrong.status).toBe(401);
    const other = await SELF.fetch(url("/v1/s/eu/files"), { headers: auth("tok-b") });
    expect(other.status).toBe(403);
    expect(await wrong.json()).toEqual({ error: "denied" });
    expect(await other.json()).toEqual({ error: "denied" });
  });

  it("bad names are 400", async () => {
    const res = await SELF.fetch(url("/v1/s/eu/files/..%2Fx"), { headers: auth("tok-a") });
    expect(res.status).toBe(400);
    const space = await SELF.fetch(url("/v1/s/EU/files"), { headers: auth("tok-a") });
    expect(space.status).toBe(400);
  });

  it("lists the token's spaces", async () => {
    const res = await SELF.fetch(url("/v1/spaces"), { headers: auth("tok-d") });
    expect(await res.json()).toEqual({ spaces: ["eu"] });
  });

  it("first write needs If-None-Match, and only once", async () => {
    expect((await put("/v1/s/eu/files/a.enc", "x", {})).status).toBe(428);
    const first = await put("/v1/s/eu/files/a.enc", "um", { "If-None-Match": "*" });
    expect(first.status).toBe(200);
    expect(first.headers.get("ETag")).toBeTruthy();
    expect((await put("/v1/s/eu/files/a.enc", "dois", { "If-None-Match": "*" })).status).toBe(412);
  });

  it("a write with a stale etag is 412 and keeps the other write", async () => {
    const first = await put("/v1/s/eu/files/b.enc", "um", { "If-None-Match": "*" });
    const etag = first.headers.get("ETag")!;
    expect((await put("/v1/s/eu/files/b.enc", "dois", { "If-Match": etag })).status).toBe(200);
    expect((await put("/v1/s/eu/files/b.enc", "três", { "If-Match": etag })).status).toBe(412);
    const read = await SELF.fetch(url("/v1/s/eu/files/b.enc"), { headers: auth("tok-a") });
    expect(await read.text()).toBe("dois");
  });

  it("reads body and etag; missing is 404", async () => {
    const written = await put("/v1/s/eu/files/c.enc", "conteúdo", { "If-None-Match": "*" });
    const read = await SELF.fetch(url("/v1/s/eu/files/c.enc"), { headers: auth("tok-a") });
    expect(read.status).toBe(200);
    expect(await read.text()).toBe("conteúdo");
    expect(read.headers.get("ETag")).toBe(written.headers.get("ETag"));
    const missing = await SELF.fetch(url("/v1/s/eu/files/nada.enc"), { headers: auth("tok-a") });
    expect(missing.status).toBe(404);
  });

  it("a read of the version the app has is 304, with nothing in it", async () => {
    const written = await put("/v1/s/eu/files/versao.enc", "um", { "If-None-Match": "*" });
    const etag = written.headers.get("ETag")!;
    const same = await SELF.fetch(url("/v1/s/eu/files/versao.enc"), {
      headers: { ...auth("tok-a"), "If-None-Match": etag },
    });
    expect(same.status).toBe(304);
    expect(await same.text()).toBe("");
    await put("/v1/s/eu/files/versao.enc", "dois", { "If-Match": etag });
    const changed = await SELF.fetch(url("/v1/s/eu/files/versao.enc"), {
      headers: { ...auth("tok-a"), "If-None-Match": etag },
    });
    expect(changed.status).toBe(200);
    expect(await changed.text()).toBe("dois");
  });

  it("lists only the space, and deletes", async () => {
    await put("/v1/s/eu/files/d.enc", "1", { "If-None-Match": "*" });
    await put("/v1/s/outra/files/e.enc", "2", { "If-None-Match": "*" }, "tok-b");
    const list = await SELF.fetch(url("/v1/s/eu/files"), { headers: auth("tok-a") });
    const names = ((await list.json()) as { files: { name: string }[] }).files.map((f) => f.name);
    expect(names).toContain("d.enc");
    expect(names).not.toContain("e.enc");
    const del = await SELF.fetch(url("/v1/s/eu/files/d.enc"), { method: "DELETE", headers: auth("tok-a") });
    expect(del.status).toBe(204);
    const gone = await SELF.fetch(url("/v1/s/eu/files/d.enc"), { headers: auth("tok-a") });
    expect(gone.status).toBe(404);
  });

  it("no CORS for browsers", async () => {
    const res = await SELF.fetch(url("/v1/s/eu/files"), {
      method: "OPTIONS",
      headers: { Origin: "https://evil.example", "Access-Control-Request-Method": "GET" },
    });
    for (const [name] of res.headers) expect(name.toLowerCase().startsWith("access-control-")).toBe(false);
  });

  it("too many failures from one IP is 429", async () => {
    let last = 0;
    for (let i = 0; i < 11; i++) {
      const res = await SELF.fetch(url("/v1/s/eu/files"), {
        headers: { ...auth(`errado-${i}`), "CF-Connecting-IP": "203.0.113.9" },
      });
      last = res.status;
    }
    expect(last).toBe(429);
  });
});

describe("backups survive a stolen token", () => {
  const day = (offset: number) => {
    const d = new Date(Date.now() + offset * 86400000);
    return d.toISOString().slice(0, 10);
  };

  it("only today's backup can be written", async () => {
    const today = `/v1/s/eu/files/aupp_backup_${day(0)}_celular.enc`;
    expect((await put(today, "hoje", { "If-None-Match": "*" })).status).toBe(200);
    const old = `/v1/s/eu/files/aupp_backup_${day(-10)}_celular.enc`;
    expect((await put(old, "falso", { "If-None-Match": "*" })).status).toBe(409);
  });

  it("a backup younger than 90 days cannot be deleted", async () => {
    const recent = `/v1/s/eu/files/aupp_backup_${day(0)}_pc.enc`;
    await put(recent, "x", { "If-None-Match": "*" });
    const del = await SELF.fetch(url(recent), { method: "DELETE", headers: auth("tok-a") });
    expect(del.status).toBe(409);
    const still = await SELF.fetch(url(recent), { headers: auth("tok-a") });
    expect(still.status).toBe(200);
  });

  it("a backup older than 90 days can go", async () => {
    const name = `/v1/s/eu/files/aupp_backup_${day(-120)}_pc.enc`;
    const del = await SELF.fetch(url(name), { method: "DELETE", headers: auth("tok-a") });
    expect(del.status).toBe(204);
  });
});
