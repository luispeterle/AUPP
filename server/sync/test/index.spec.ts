// The Worker: the sealed backups of each space, conditional writes, and
// nothing for whoever has no token. Made-up tokens and content.
import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";

const base = "https://sync.example";
const auth = (token: string) => ({ Authorization: `Bearer ${token}` });
const url = (path: string) => `${base}${path}`;

async function put(path: string, body: string, headers: Record<string, string>, token = "tok-a") {
  return SELF.fetch(url(path), { method: "PUT", body, headers: { ...auth(token), ...headers } });
}

const day = (offset: number) => new Date(Date.now() + offset * 86400000).toISOString().slice(0, 10);
const backup = (device: string, offset = 0, space = "eu") =>
  `/v1/s/${space}/files/aupp_backup_${day(offset)}_${device}.enc`;

describe("worker", () => {
  it("health needs no token", async () => {
    const res = await SELF.fetch(url("/v1/health"));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: true });
  });

  it("status needs a token and, with no targets, lists none", async () => {
    expect((await SELF.fetch(url("/v1/status"))).status).toBe(401);
    const res = await SELF.fetch(url("/v1/status"), { headers: auth("tok-b") });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ resumo: "Tudo no ar", alvos: [] });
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

  it("the old sync is gone: only backups in the folder, no notices, no list of spaces", async () => {
    expect((await put("/v1/s/eu/files/aupp_sync.enc", "x", { "If-None-Match": "*" })).status).toBe(400);
    expect((await put("/v1/s/eu/files/c-0123.enc", "x", { "If-None-Match": "*" })).status).toBe(400);
    expect((await SELF.fetch(url("/v1/s/eu/files/aupp_sync.enc"), { headers: auth("tok-a") })).status).toBe(400);
    const notices = await SELF.fetch(url("/v1/s/eu/avisos"), { headers: { ...auth("tok-a"), Upgrade: "websocket" } });
    expect(notices.status).toBe(404);
    expect((await SELF.fetch(url("/v1/spaces"), { headers: auth("tok-a") })).status).toBe(404);
  });

  it("first write needs If-None-Match, and only once", async () => {
    expect((await put(backup("a"), "x", {})).status).toBe(428);
    const first = await put(backup("a"), "um", { "If-None-Match": "*" });
    expect(first.status).toBe(200);
    expect(first.headers.get("ETag")).toBeTruthy();
    expect((await put(backup("a"), "dois", { "If-None-Match": "*" })).status).toBe(412);
  });

  it("a write with a stale etag is 412 and keeps the other write", async () => {
    const first = await put(backup("b"), "um", { "If-None-Match": "*" });
    const etag = first.headers.get("ETag")!;
    expect((await put(backup("b"), "dois", { "If-Match": etag })).status).toBe(200);
    expect((await put(backup("b"), "três", { "If-Match": etag })).status).toBe(412);
    const read = await SELF.fetch(url(backup("b")), { headers: auth("tok-a") });
    expect(await read.text()).toBe("dois");
  });

  it("reads body and etag; missing is 404", async () => {
    const written = await put(backup("c"), "conteúdo", { "If-None-Match": "*" });
    const read = await SELF.fetch(url(backup("c")), { headers: auth("tok-a") });
    expect(read.status).toBe(200);
    expect(await read.text()).toBe("conteúdo");
    expect(read.headers.get("ETag")).toBe(written.headers.get("ETag"));
    const missing = await SELF.fetch(url(backup("nada")), { headers: auth("tok-a") });
    expect(missing.status).toBe(404);
  });

  it("lists only the space", async () => {
    await put(backup("d"), "1", { "If-None-Match": "*" });
    await put(backup("e", 0, "outra"), "2", { "If-None-Match": "*" }, "tok-b");
    const list = await SELF.fetch(url("/v1/s/eu/files"), { headers: auth("tok-a") });
    const names = ((await list.json()) as { files: { name: string }[] }).files.map((f) => f.name);
    expect(names).toContain(`aupp_backup_${day(0)}_d.enc`);
    expect(names).not.toContain(`aupp_backup_${day(0)}_e.enc`);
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
