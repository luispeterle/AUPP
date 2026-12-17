import { cloudflareTest } from "@cloudflare/vitest-plugin";
import { defineConfig } from "vitest/config";

// Test tokens: "tok-a" may use space "eu", "tok-b" space "outra", "tok-d"
// space "eu" and the Dinzo bridge.
const sha = async (text: string) =>
  Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text))))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");

export default defineConfig(async () => ({
  plugins: [
    cloudflareTest({
      wrangler: { configPath: "./wrangler.jsonc" },
      miniflare: {
        bindings: {
          TOKENS: JSON.stringify({
            [await sha("tok-a")]: ["eu"],
            [await sha("tok-b")]: ["outra"],
            [await sha("tok-d")]: ["eu", "dinzo"],
          }),
          DINZO_KEY: "dz_live_servidor",
          // A made-up user: logs in with "auth-ana" (what her password derives).
          USERS: JSON.stringify({
            ana: { auth: await sha("auth-ana"), scopes: ["eu", "dinzo"] },
          }),
          BRAPI_TOKEN: "brapi-do-servidor",
          SEC_CONTACT: "AUPP contato@exemplo.invalid",
          WEB_HOST: "app.example",
          API_HOST: "api.example",
        },
        // What the Worker sends out comes back as an echo: the tests see
        // exactly what the Dinzo would receive.
        outboundService: async (request: Request) =>
          new Response(
            JSON.stringify({
              url: request.url,
              method: request.method,
              authorization: request.headers.get("Authorization"),
              userAgent: request.headers.get("User-Agent"),
              body: request.method === "GET" ? null : await request.text(),
            }),
            {
              status: 200,
              headers: { "Content-Type": "application/json", RateLimit: "limit=120, remaining=119", "Retry-After": "7" },
            },
          ),
      },
    }),
  ],
}));
