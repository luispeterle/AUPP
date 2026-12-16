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
        },
      },
    }),
  ],
}));
