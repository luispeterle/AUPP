//! The AUPP sync server, in Rust (workers-rs). It keeps the files each device
//! seals (AES-256-GCM with a key that never leaves the devices) in R2, one
//! folder per space (person), and lets a device read and write only the
//! spaces its token or session allows. It never sees a key, an amount or a
//! name: only sealed bytes. It also logs people in (what the password
//! derives, never the password), relays the Dinzo and a fixed list of public
//! APIs (the keys stay here), and serves the web app on its own host.

use serde::Deserialize;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use worker::js_sys;
use worker::wasm_bindgen::{JsCast, JsValue};
use worker::*;

const MAX_BODY: usize = 50 * 1024 * 1024;
const DAY_MS: f64 = 86_400_000.0;

/// The scope that lets a token use the Dinzo bridge; never a space.
const DINZO_SCOPE: &str = "dinzo";

/// Sessions live here in R2; no space name can start with "_".
const SESSIONS: &str = "_sessions/";

const DINZO: &str = "https://api.dinzo.com.br";

/// The public APIs the app uses, called here: in the browser they have no
/// CORS, and the keys never leave the Worker. Nothing outside this list.
const RELAY_HOSTS: &[&str] = &[
    "brapi.dev",
    "query1.finance.yahoo.com",
    "query2.finance.yahoo.com",
    "api.coingecko.com",
    "api.kraken.com",
    "mempool.space",
    "api.bcb.gov.br",
    "olinda.bcb.gov.br",
    "dados.cvm.gov.br",
    "www.rad.cvm.gov.br",
    "www.sec.gov",
    "data.sec.gov",
    "api.openfigi.com",
];

/// What every page of the app carries: no other site frames it, it talks
/// only to its own origin (and Google's fonts, which Flutter fetches for
/// glyphs it lacks), and it says nothing of where it came from.
const PAGE_HEADERS: &[(&str, &str)] = &[
    (
        "Content-Security-Policy",
        "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; \
         style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; \
         font-src 'self' data: https://fonts.gstatic.com; \
         connect-src 'self' https://fonts.gstatic.com; worker-src 'self' blob:; \
         frame-ancestors 'none'; base-uri 'self'; form-action 'none'",
    ),
    ("Referrer-Policy", "no-referrer"),
    ("Strict-Transport-Security", "max-age=31536000; includeSubDomains"),
    ("X-Content-Type-Options", "nosniff"),
    ("Cross-Origin-Opener-Policy", "same-origin"),
    ("Permissions-Policy", "camera=(self), microphone=(), geolocation=()"),
];

// ---------------------------------------------------------------------------
// Small helpers

fn json_response(status: u16, body: Value) -> Result<Response> {
    let headers = Headers::new();
    headers.set("Content-Type", "application/json")?;
    headers.set("Cache-Control", "no-store")?;
    Ok(Response::from_json(&body)?
        .with_status(status)
        .with_headers(headers))
}

fn denied(status: u16) -> Result<Response> {
    json_response(status, json!({ "error": "denied" }))
}

fn error(status: u16, what: &str) -> Result<Response> {
    json_response(status, json!({ "error": what }))
}

fn sha256_hex(text: &str) -> String {
    Sha256::digest(text.as_bytes())
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

/// Equal in constant time for equal lengths: every byte is compared.
fn same_text(a: &str, b: &str) -> bool {
    let (x, y) = (a.as_bytes(), b.as_bytes());
    if x.len() != y.len() {
        return false;
    }
    x.iter().zip(y).fold(0u8, |acc, (p, q)| acc | (p ^ q)) == 0
}

fn now_ms() -> f64 {
    js_sys::Date::now()
}

fn iso(ms: f64) -> String {
    String::from(js_sys::Date::new(&JsValue::from_f64(ms)).to_iso_string())
}

fn random_bytes(n: u32) -> Result<Vec<u8>> {
    let crypto = js_sys::Reflect::get(&js_sys::global(), &"crypto".into())?;
    let get: js_sys::Function =
        js_sys::Reflect::get(&crypto, &"getRandomValues".into())?.dyn_into()?;
    let bytes = js_sys::Uint8Array::new_with_length(n);
    get.call1(&crypto, &bytes)?;
    Ok(bytes.to_vec())
}

fn base64url(bytes: &[u8]) -> String {
    const ALPHABET: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    let mut out = String::new();
    for chunk in bytes.chunks(3) {
        let n = chunk.iter().enumerate().fold(0u32, |acc, (i, b)| acc | (*b as u32) << (16 - 8 * i));
        for i in 0..=chunk.len() {
            out.push(ALPHABET[((n >> (18 - 6 * i)) & 63) as usize] as char);
        }
    }
    out
}

/// A text binding (secret or variable), absent when not set.
fn text(env: &Env, name: &str) -> Option<String> {
    env.secret(name)
        .map(|s| s.to_string())
        .or_else(|_| env.var(name).map(|v| v.to_string()))
        .ok()
}

/// A path segment percent-decoded; None when it is not valid UTF-8 or a
/// broken escape.
fn decode_segment(segment: &str) -> Option<String> {
    let bytes = segment.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            let hex = segment.get(i + 1..i + 3)?;
            out.push(u8::from_str_radix(hex, 16).ok()?);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

/// A file or space name: `^[a-z0-9][a-z0-9._-]{0,80}$`.
fn valid_name(name: &str) -> bool {
    let bytes = name.as_bytes();
    !bytes.is_empty()
        && bytes.len() <= 81
        && (bytes[0].is_ascii_lowercase() || bytes[0].is_ascii_digit())
        && bytes[1..]
            .iter()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || b"._-".contains(c))
}

/// Days since 1970-01-01 of a civil date (proleptic Gregorian).
fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// Days from today (UTC) to a daily backup's day
/// (`aupp_backup_YYYY-MM-DD_<device>.enc`); None for other files.
fn backup_age(name: &str) -> Option<i64> {
    let rest = name.strip_prefix("aupp_backup_")?;
    let (day, device) = rest.split_at_checked(10)?;
    let device = device.strip_prefix('_')?.strip_suffix(".enc")?;
    if device.is_empty()
        || !device
            .bytes()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == b'-')
    {
        return None;
    }
    let parts: Vec<&str> = day.split('-').collect();
    if parts.len() != 3
        || parts[0].len() != 4
        || parts[1].len() != 2
        || parts[2].len() != 2
        || !day.bytes().all(|c| c.is_ascii_digit() || c == b'-')
    {
        return None;
    }
    let (y, m, d): (i64, i64, i64) = (
        parts[0].parse().ok()?,
        parts[1].parse().ok()?,
        parts[2].parse().ok()?,
    );
    if !(1..=12).contains(&m) || !(1..=31).contains(&d) {
        return None;
    }
    let day_ms = days_from_civil(y, m, d) as f64 * DAY_MS;
    Some(((now_ms() - day_ms) / DAY_MS).floor() as i64)
}

fn strip_quotes(etag: &str) -> String {
    let e = etag.trim();
    let e = e.strip_prefix("W/").unwrap_or(e);
    let e = e.strip_prefix('"').unwrap_or(e);
    e.strip_suffix('"').unwrap_or(e).to_string()
}

fn bearer(req: &Request) -> Option<String> {
    if let Some(header) = req.headers().get("Authorization").ok().flatten() {
        return header.strip_prefix("Bearer ").map(str::to_string).filter(|t| !t.is_empty());
    }
    // A WebSocket from the browser cannot set headers: the token comes as
    // the protocol after "aupp".
    let protocols = req.headers().get("Sec-WebSocket-Protocol").ok()??;
    let mut list = protocols.split(',').map(str::trim);
    if list.next()? != NOTICE_PROTOCOL {
        return None;
    }
    list.next().map(str::to_string).filter(|t| !t.is_empty())
}

/// A response rebuilt with [headers] and the same status and streamed body.
fn rebuild(response: Response, headers: Headers) -> Response {
    let status = response.status_code();
    let (_, body) = response.into_parts();
    ResponseBuilder::new()
        .with_status(status)
        .with_headers(headers)
        .body(body)
}

// ---------------------------------------------------------------------------
// Who is asking

#[derive(Deserialize)]
struct Session {
    #[serde(default)]
    user: String,
    scopes: Vec<String>,
    exp: f64,
    /// The start of the login hash when it was made: a password changed
    /// since ends the session.
    #[serde(default)]
    tag: String,
}

/// The users as they are now (USERS).
fn users(env: &Env) -> serde_json::Map<String, Value> {
    text(env, "USERS")
        .and_then(|t| serde_json::from_str(&t).ok())
        .unwrap_or_default()
}

fn scopes_in(entry: &Value) -> Vec<String> {
    entry
        .get("scopes")
        .and_then(Value::as_array)
        .map(|l| l.iter().filter_map(|s| s.as_str().map(str::to_string)).collect())
        .unwrap_or_default()
}

fn auth_tag(entry: &Value) -> String {
    entry
        .get("auth")
        .and_then(Value::as_str)
        .unwrap_or("")
        .chars()
        .take(16)
        .collect()
}

async fn session_of(token: &str, env: &Env) -> Result<Option<Vec<String>>> {
    let bucket = env.bucket("FILES")?;
    let Some(object) = bucket.get(format!("{SESSIONS}{}", sha256_hex(token))).execute().await? else {
        return Ok(None);
    };
    let Some(body) = object.body() else {
        return Ok(None);
    };
    let Ok(session) = serde_json::from_str::<Session>(&body.text().await?) else {
        return Ok(None);
    };
    if session.exp <= now_ms() {
        return Ok(None);
    }
    // The user as she is now: gone, or another password, ends it; and only
    // what she may use today.
    let all = users(env);
    let Some(entry) = all.get(&session.user) else {
        return Ok(None);
    };
    if session.tag.is_empty() || !same_text(&session.tag, &auth_tag(entry)) {
        return Ok(None);
    }
    let now = scopes_in(entry);
    Ok(Some(session.scopes.into_iter().filter(|s| now.contains(s)).collect()))
}

/// The scopes of the request's token (a device's, from TOKENS) or session
/// (from logging in); None when it has none valid.
async fn scopes_of(req: &Request, env: &Env) -> Result<Option<Vec<String>>> {
    let Some(token) = bearer(req) else {
        return Ok(None);
    };
    let hash = sha256_hex(&token);
    let tokens: serde_json::Map<String, Value> = text(env, "TOKENS")
        .and_then(|t| serde_json::from_str(&t).ok())
        .unwrap_or_default();
    let mut found = None;
    for (known, scopes) in &tokens {
        if same_text(known, &hash) {
            if let Some(list) = scopes.as_array() {
                found = Some(list.iter().filter_map(|s| s.as_str().map(str::to_string)).collect());
            }
        }
    }
    if found.is_some() {
        return Ok(found);
    }
    session_of(&token, env).await
}

async fn slow_down_or_deny(req: &Request, env: &Env) -> Result<Response> {
    let ip = req
        .headers()
        .get("CF-Connecting-IP")?
        .unwrap_or_else(|| "unknown".to_string());
    if env.rate_limiter("AUTH_FAILURES")?.limit(ip).await?.success {
        denied(401)
    } else {
        error(429, "slow down")
    }
}

// ---------------------------------------------------------------------------
// Logging in

#[derive(Deserialize)]
struct LoginBody {
    user: Option<String>,
    auth: Option<String>,
    device: Option<String>,
}

/// What the password derives (never the password) against the stored hash;
/// the same answer and work for a wrong password and an unknown user.
async fn login(mut req: Request, env: &Env) -> Result<Response> {
    let Ok(body) = req.json::<LoginBody>().await else {
        return error(400, "body");
    };
    let user = body.user.unwrap_or_default().trim().to_lowercase();
    let auth = body.auth.unwrap_or_default();
    let users = users(env);
    let entry = users.get(&user);
    let stored = entry
        .and_then(|e| e.get("auth"))
        .and_then(Value::as_str)
        .unwrap_or("0000000000000000000000000000000000000000000000000000000000000000");
    let matches = same_text(stored, &sha256_hex(&auth));
    let (Some(entry), true, false) = (entry, matches, auth.is_empty()) else {
        return slow_down_or_deny(&req, env).await;
    };
    let scopes = scopes_in(entry);
    let days = if body.device.as_deref() == Some("app") { 365.0 } else { 30.0 };
    let exp = now_ms() + days * DAY_MS;
    let token = base64url(&random_bytes(32)?);
    env.bucket("FILES")?
        .put(
            format!("{SESSIONS}{}", sha256_hex(&token)),
            json!({ "user": user, "scopes": scopes, "exp": exp, "tag": auth_tag(entry) }).to_string(),
        )
        .execute()
        .await?;
    let keys = entry.get("keys").filter(|k| k.is_object()).cloned().unwrap_or(json!({}));
    json_response(
        200,
        json!({ "token": token, "scopes": scopes, "keys": keys, "expires": iso(exp) }),
    )
}

// ---------------------------------------------------------------------------
// Files of a space

async fn files(mut req: Request, env: &Env, space: &str, rest: &[&str]) -> Result<Response> {
    let bucket = env.bucket("FILES")?;
    let prefix = format!("{space}/");
    if rest.is_empty() {
        if req.method() != Method::Get {
            return error(405, "method");
        }
        let mut list = Vec::new();
        let mut cursor: Option<String> = None;
        loop {
            let mut query = bucket.list().prefix(prefix.clone());
            if let Some(c) = cursor.take() {
                query = query.cursor(c);
            }
            let page = query.execute().await?;
            for o in page.objects() {
                list.push(json!({
                    "name": o.key()[prefix.len()..].to_string(),
                    "size": o.size(),
                    "etag": o.http_etag(),
                    "uploaded": iso(o.uploaded().as_millis() as f64),
                }));
            }
            if !page.truncated() {
                break;
            }
            cursor = page.cursor();
            if cursor.is_none() {
                break;
            }
        }
        return json_response(200, json!({ "files": list }));
    }
    if rest.len() != 1 {
        return error(400, "name");
    }
    let Some(name) = decode_segment(rest[0]) else {
        return error(400, "name");
    };
    if !valid_name(&name) {
        return error(400, "name");
    }
    let key = format!("{prefix}{name}");

    match req.method() {
        Method::Get => {
            // The version the app already has: 304 and nothing comes again.
            let known = req.headers().get("If-None-Match")?;
            let mut get = bucket.get(&key);
            if let Some(etag) = &known {
                get = get.only_if(Conditional {
                    etag_does_not_match: Some(strip_quotes(etag)),
                    ..Default::default()
                });
            }
            let Some(object) = get.execute().await? else {
                return error(404, "missing");
            };
            let Some(body) = object.body() else {
                if known.is_some() {
                    let headers = Headers::new();
                    headers.set("ETag", &object.http_etag())?;
                    headers.set("Cache-Control", "no-store")?;
                    return Ok(Response::empty()?.with_status(304).with_headers(headers));
                }
                return error(404, "missing");
            };
            let headers = Headers::new();
            headers.set("ETag", &object.http_etag())?;
            headers.set("Content-Type", "application/octet-stream")?;
            headers.set("Cache-Control", "no-store")?;
            Ok(ResponseBuilder::new()
                .with_headers(headers)
                .body(body.response_body()?))
        }
        Method::Put => {
            // Only today's backup is written (a day of slack for time zones):
            // a stolen token cannot rewrite the history.
            if let Some(age) = backup_age(&name) {
                if !(-1..=1).contains(&age) {
                    return error(409, "kept");
                }
            }
            let if_match = req.headers().get("If-Match")?;
            let if_none_match = req.headers().get("If-None-Match")?;
            if if_match.is_none() && if_none_match.as_deref() != Some("*") {
                return error(428, "precondition required");
            }
            let declared: usize = req
                .headers()
                .get("Content-Length")?
                .and_then(|l| l.parse().ok())
                .unwrap_or(0);
            if declared > MAX_BODY {
                return error(413, "too large");
            }
            let body = req.bytes().await?;
            if body.len() > MAX_BODY {
                return error(413, "too large");
            }
            let condition = match if_match {
                Some(etag) => Conditional {
                    etag_matches: Some(strip_quotes(&etag)),
                    ..Default::default()
                },
                None => Conditional {
                    etag_does_not_match: Some("*".to_string()),
                    ..Default::default()
                },
            };
            let Some(written) = bucket.put(&key, body).only_if(condition).execute().await? else {
                return error(412, "changed");
            };
            // The main file (not a backup, not one of its pieces, which come
            // before it): every device open on the space hears now.
            if backup_age(&name).is_none() && !name.starts_with("c-") {
                let _ = notify(env, space, &name, &written.http_etag()).await;
            }
            let mut response = json_response(200, json!({ "etag": written.http_etag() }))?;
            response.headers_mut().set("ETag", &written.http_etag())?;
            Ok(response)
        }
        Method::Delete => {
            // Backups go only after 90 days, as the app prunes them.
            if let Some(age) = backup_age(&name) {
                if age <= 90 {
                    return error(409, "kept");
                }
            }
            bucket.delete(&key).await?;
            Ok(Response::empty()?.with_status(204))
        }
        _ => error(405, "method"),
    }
}

// ---------------------------------------------------------------------------
// Calling out: the Dinzo and the public APIs

async fn send_out(
    req: &mut Request,
    url: &str,
    headers: Headers,
    with_body: bool,
) -> Result<Response> {
    let mut init = RequestInit::new();
    init.with_method(req.method()).with_headers(headers);
    if with_body {
        let bytes = req.bytes().await?;
        let array = js_sys::Uint8Array::from(bytes.as_slice());
        init.with_body(Some(array.into()));
    }
    Fetch::Request(Request::new_with_init(url, &init)?).send().await
}

fn copy_headers(from: &Headers, names: &[&str]) -> Result<Headers> {
    let out = Headers::new();
    out.set("Cache-Control", "no-store")?;
    for name in names {
        if let Some(value) = from.get(name)? {
            out.set(name, &value)?;
        }
    }
    Ok(out)
}

/// The Dinzo, called with the server's key. Only its API paths.
async fn dinzo(mut req: Request, env: &Env, rest: &[&str], search: &str) -> Result<Response> {
    let path = rest.join("/");
    if !(path == "mcp" || (rest.first() == Some(&"v1") && rest.len() > 1)) {
        return error(404, "not found");
    }
    let Some(key) = text(env, "DINZO_KEY") else {
        return error(503, "unavailable");
    };
    let headers = Headers::new();
    headers.set("Authorization", &format!("Bearer {key}"))?;
    for name in ["Content-Type", "Accept"] {
        if let Some(value) = req.headers().get(name)? {
            headers.set(name, &value)?;
        }
    }
    let with_body = !matches!(req.method(), Method::Get | Method::Head);
    let upstream = send_out(&mut req, &format!("{DINZO}/{path}{search}"), headers, with_body).await?;
    let out = copy_headers(
        upstream.headers(),
        &["Content-Type", "Retry-After", "RateLimit", "RateLimit-Policy"],
    )?;
    Ok(rebuild(upstream, out))
}

async fn relay(mut req: Request, env: &Env, rest: &[&str], search: &str) -> Result<Response> {
    let host = rest.first().copied().unwrap_or("");
    if !RELAY_HOSTS.contains(&host) || !matches!(req.method(), Method::Get | Method::Post) {
        return error(404, "not found");
    }
    let target = format!("https://{host}/{}{search}", rest[1..].join("/"));
    match Url::parse(&target) {
        Ok(url) if url.host_str() == Some(host) => {}
        _ => return error(404, "not found"),
    }
    let headers = Headers::new();
    headers.set("User-Agent", "AUPP")?;
    for name in ["Accept", "Content-Type"] {
        if let Some(value) = req.headers().get(name)? {
            headers.set(name, &value)?;
        }
    }
    if host == "brapi.dev" {
        if let Some(token) = text(env, "BRAPI_TOKEN") {
            headers.set("Authorization", &format!("Bearer {token}"))?;
        }
    }
    if host.ends_with("sec.gov") {
        if let Some(contact) = text(env, "SEC_CONTACT") {
            headers.set("User-Agent", &contact)?;
        }
    }
    let with_body = req.method() == Method::Post;
    let upstream = send_out(&mut req, &target, headers, with_body).await?;
    let out = copy_headers(
        upstream.headers(),
        &["Content-Type", "Last-Modified", "Retry-After"],
    )?;
    Ok(rebuild(upstream, out))
}

// ---------------------------------------------------------------------------
// The web app

/// A file of the app, on the web host only, with [PAGE_HEADERS].
async fn page(req: Request, env: &Env, host: &str) -> Result<Response> {
    let web_host = text(env, "WEB_HOST");
    if web_host.as_deref() != Some(host) || !matches!(req.method(), Method::Get | Method::Head) {
        return error(404, "not found");
    }
    let response = env.assets("ASSETS")?.fetch_request(req).await?;
    let headers = Headers::new();
    for (name, value) in response.headers().entries() {
        headers.append(&name, &value)?;
    }
    for (name, value) in PAGE_HEADERS {
        headers.set(name, value)?;
    }
    Ok(rebuild(response, headers))
}

// ---------------------------------------------------------------------------
// Notices: each device open on a space keeps a WebSocket to that space's
// room; a file written there is told to all of them at once, so they fetch
// it now instead of at the next check. Only the name and version go out.

const NOTICE_PROTOCOL: &str = "aupp";

async fn notify(env: &Env, space: &str, name: &str, etag: &str) -> Result<()> {
    let init = RequestInit {
        method: Method::Post,
        body: Some(json!({ "name": name, "etag": etag }).to_string().into()),
        ..Default::default()
    };
    let req = Request::new_with_init("https://avisos/aviso", &init)?;
    env.durable_object("NOTICES")?
        .id_from_name(space)?
        .get_stub()?
        .fetch_with_request(req)
        .await?;
    Ok(())
}

#[durable_object]
pub struct Notices {
    state: State,
}

impl DurableObject for Notices {
    fn new(state: State, _env: Env) -> Self {
        // A ping keeps the connection open without waking the room.
        if let Ok(pair) = worker::worker_sys::WebSocketRequestResponsePair::new("ping", "pong") {
            state.set_websocket_auto_response(&pair);
        }
        Self { state }
    }

    async fn fetch(&self, mut req: Request) -> Result<Response> {
        if req.method() == Method::Post {
            let text = req.text().await?;
            for ws in self.state.get_websockets() {
                let _ = ws.send_with_str(&text);
            }
            return Ok(Response::empty()?.with_status(204));
        }
        let pair = WebSocketPair::new()?;
        self.state.accept_web_socket(&pair.server);
        let mut response = Response::from_websocket(pair.client)?;
        response.headers_mut().set("Sec-WebSocket-Protocol", NOTICE_PROTOCOL)?;
        Ok(response)
    }

    async fn websocket_message(&self, _ws: WebSocket, _message: WebSocketIncomingMessage) -> Result<()> {
        Ok(())
    }

    async fn websocket_close(&self, ws: WebSocket, code: usize, reason: String, _clean: bool) -> Result<()> {
        let _ = ws.close(Some(code as u16), Some(reason));
        Ok(())
    }

    async fn websocket_error(&self, _ws: WebSocket, _error: Error) -> Result<()> {
        Ok(())
    }
}

// ---------------------------------------------------------------------------

#[event(fetch)]
async fn fetch(req: Request, env: Env, _ctx: Context) -> Result<Response> {
    let url = req.url()?;
    let path = url.path().to_string();
    let search = url.query().map(|q| format!("?{q}")).unwrap_or_default();
    let host = url.host_str().unwrap_or("").to_string();
    let parts: Vec<&str> = path.split('/').filter(|p| !p.is_empty()).collect();
    let method = req.method();

    if method == Method::Get && path == "/v1/health" {
        return json_response(200, json!({ "ok": true }));
    }
    if parts.first() != Some(&"v1") {
        return page(req, &env, &host).await;
    }
    if method == Method::Post && path == "/v1/login" {
        return login(req, &env).await;
    }

    let Some(scopes) = scopes_of(&req, &env).await? else {
        return slow_down_or_deny(&req, &env).await;
    };

    match parts.get(1).copied() {
        Some("spaces") if parts.len() == 2 && method == Method::Get => {
            let spaces: Vec<&String> = scopes.iter().filter(|s| *s != DINZO_SCOPE).collect();
            json_response(200, json!({ "spaces": spaces }))
        }
        Some("logout") if parts.len() == 2 && method == Method::Post => {
            if let Some(token) = bearer(&req) {
                env.bucket("FILES")?
                    .delete(format!("{SESSIONS}{}", sha256_hex(&token)))
                    .await?;
            }
            Ok(Response::empty()?.with_status(204))
        }
        Some("ext") => relay(req, &env, &parts[2..], &search).await,
        Some("dinzo") => {
            if !scopes.iter().any(|s| s == DINZO_SCOPE) {
                return denied(403);
            }
            dinzo(req, &env, &parts[2..], &search).await
        }
        Some("s") if parts.len() == 4 && parts[3] == "avisos" && method == Method::Get => {
            let space = parts[2];
            if !valid_name(space) {
                return error(400, "name");
            }
            if space == DINZO_SCOPE || !scopes.iter().any(|s| s == space) {
                return denied(403);
            }
            if req.headers().get("Upgrade")?.as_deref() != Some("websocket") {
                return error(426, "websocket");
            }
            env.durable_object("NOTICES")?
                .id_from_name(space)?
                .get_stub()?
                .fetch_with_request(req)
                .await
        }
                Some("s") if parts.get(3) == Some(&"files") => {
            let space = parts[2];
            if !valid_name(space) {
                return error(400, "name");
            }
            if space == DINZO_SCOPE || !scopes.iter().any(|s| s == space) {
                return denied(403);
            }
            files(req, &env, space, &parts[4..]).await
        }
        _ => error(404, "not found"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names() {
        assert!(valid_name("aupp_sync.enc"));
        assert!(valid_name("p-0a1b2c3d"));
        assert!(!valid_name("_sessions"));
        assert!(!valid_name("Maiuscula"));
        assert!(!valid_name("a/b"));
        assert!(!valid_name(&"a".repeat(82)));
    }

    #[test]
    fn civil_days() {
        assert_eq!(days_from_civil(1970, 1, 1), 0);
        assert_eq!(days_from_civil(2026, 12, 16), 20_803);
        assert_eq!(days_from_civil(2000, 3, 1), 11_017);
    }

    #[test]
    fn decoding() {
        assert_eq!(decode_segment("a%2Eb").as_deref(), Some("a.b"));
        assert_eq!(decode_segment("a%"), None);
        assert_eq!(decode_segment("%ZZ"), None);
    }

    #[test]
    fn base64_url() {
        assert_eq!(base64url(b"hi"), "aGk");
        assert_eq!(base64url(&[0xfb, 0xff]), "-_8");
    }

    #[test]
    fn comparing() {
        assert!(same_text("abc", "abc"));
        assert!(!same_text("abc", "abd"));
        assert!(!same_text("abc", "ab"));
    }
}
