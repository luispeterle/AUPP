// Notices: a device open on a space hears at once when a data file there is
// written. Made-up tokens and content.
import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";

const base = "https://sync.example";

async function listen(space: string, token: string) {
  const res = await SELF.fetch(`${base}/v1/s/${space}/avisos`, {
    headers: { Upgrade: "websocket", "Sec-WebSocket-Protocol": `aupp, ${token}` },
  });
  return res;
}

function nextMessage(ws: WebSocket): Promise<string> {
  return new Promise((resolve) => {
    ws.addEventListener("message", (e) => resolve(String(e.data)), { once: true });
  });
}

describe("notices", () => {
  it("a write is heard by the devices open on the space", async () => {
    const res = await listen("eu", "tok-a");
    expect(res.status).toBe(101);
    expect(res.headers.get("Sec-WebSocket-Protocol")).toBe("aupp");
    const ws = res.webSocket!;
    ws.accept();
    const heard = nextMessage(ws);
    const put = await SELF.fetch(`${base}/v1/s/eu/files/aviso.enc`, {
      method: "PUT",
      body: "novo",
      headers: { Authorization: "Bearer tok-a", "If-None-Match": "*" },
    });
    expect(put.status).toBe(200);
    const notice = JSON.parse(await heard);
    expect(notice).toEqual({ name: "aviso.enc", etag: put.headers.get("ETag") });
    ws.close();
  });

  it("another person's space is refused, a wrong token too", async () => {
    expect((await listen("outra", "tok-a")).status).toBe(403);
    expect((await listen("eu", "errado")).status).toBe(401);
  });
});
