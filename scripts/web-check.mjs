// Opens the web build in headless Chromium in real time (virtual time stalls
// the sqlite worker), prints its console and saves a screenshot.
// Usage: node scripts/web-check.mjs <url> <seconds> <png> [js to eval at end]
import { spawn } from 'node:child_process';
import { writeFileSync, rmSync } from 'node:fs';
const [url, seconds = '25', png = 'shot.png', evalJs] = process.argv.slice(2);
const prof = process.env.WEB_CHECK_PROFILE ?? '/tmp/aupp-web-check';
rmSync(prof, { recursive: true, force: true });
const chrome = spawn('chromium', ['--headless=new', '--no-sandbox', '--enable-unsafe-swiftshader',
  `--user-data-dir=${prof}`, '--remote-debugging-port=9333', '--window-size=1280,800', 'about:blank'],
  { stdio: 'ignore' });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let target;
for (let i = 0; i < 50 && !target; i++) {
  try {
    const list = await (await fetch('http://127.0.0.1:9333/json')).json();
    target = list.find((t) => t.type === 'page');
  } catch { await sleep(200); }
}
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((r) => ws.addEventListener('open', r));
let id = 0; const pending = new Map();
const send = (method, params = {}) => new Promise((resolve) => {
  const n = ++id; pending.set(n, resolve); ws.send(JSON.stringify({ id: n, method, params }));
});
ws.addEventListener('message', (e) => {
  const m = JSON.parse(e.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result ?? m.error); pending.delete(m.id); return; }
  if (m.method === 'Runtime.consoleAPICalled') {
    console.log('[console]', m.params.args.map((a) => a.value ?? a.description ?? '').join(' ').replace(/\x1b\[[0-9;]*m/g, ''));
  } else if (m.method === 'Runtime.exceptionThrown') {
    const d = m.params.exceptionDetails; console.log('[exception]', d.exception?.description ?? d.text);
  } else if (m.method === 'Log.entryAdded') {
    console.log('[log]', m.params.entry.level, m.params.entry.text, m.params.entry.url ?? '');
  }
});
await send('Runtime.enable'); await send('Log.enable'); await send('Page.enable');
await send('Page.navigate', { url });
await sleep(Number(seconds) * 1000);
if (evalJs) {
  const r = await send('Runtime.evaluate', { expression: evalJs, awaitPromise: true, returnByValue: true });
  console.log('[eval]', JSON.stringify(r.result?.value ?? r));
}
const shot = await send('Page.captureScreenshot', { format: 'png' });
writeFileSync(png, Buffer.from(shot.data, 'base64'));
ws.close(); chrome.kill();
process.exit(0);
