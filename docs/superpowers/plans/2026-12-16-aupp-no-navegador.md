# AUPP no navegador (Flutter web wasm) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** O AUPP abre no navegador (build wasm), com o banco da pessoa guardado no próprio navegador, sincronizado pelo servidor da Fase 1, e servido pelo mesmo Worker.

**Architecture:** O app web é o mesmo app: o banco é o sqlite em wasm (`sqflite_common_ffi_web`, guardado no IndexedDB). Tudo o que hoje é arquivo no aparelho (bases do sync, cópias de segurança, o arquivo esperando para ser aplicado) passa por `LocalBlobs`: arquivos no desktop/Android, bytes no IndexedDB no navegador. A rede do sync passa a `package:http`, que roda nos dois. O Worker serve o app e a API na mesma origem: sem CORS, e a Dinzo vai pela ponte que já existe.

**Tech Stack:** Flutter 3.50 (`flutter build web --wasm`), sqflite_common_ffi_web, package:http, Cloudflare Workers (static assets + a API de `server/sync`).

**Spec:** pedidos do usuário em 2026-12-16 (Fase 3): "começa fazer mig pra poder dar deploy no flutter wasm"; "no BUILD web eu chumbo domínio... vai ser servido por exemplo em aupp.<domínio>"; "logou uma vez já era, não tem que ficar relogando toda hora, expira em uns 30 dias, banco ainda vai existir local, até porque quero poder add lançamento manual sem internet"; a ponte da Dinzo resolve o CORS; segurança: "não pode vazar quanto nós temos de dinheiro".

## Global Constraints

- O domínio só entra no build (`--dart-define=AUPP_SERVER=https://…`, lido de `private/sync.env`); nunca token, chave ou nome no build, no git ou no código.
- O servidor continua vendo só bytes selados (AES-256-GCM); a chave do espaço nunca sai do aparelho/navegador.
- A sessão no navegador dura 30 dias desde a última configuração; depois, pede token e chave de novo. O banco local fica (offline continua funcionando).
- Sem CORS no Worker: o app web chama `/v1/...` na mesma origem.
- Desktop e Android continuam iguais (a suíte inteira passa a cada tarefa).
- Textos novos em pt-BR; `kIsWeb` decide, nunca `Platform.*` direto em código que roda no navegador.

## Review Focus

- Navegador sem rede ao abrir: o app abre com o banco local e deixa lançar à mão; o sync tenta depois.
- Duas abas abertas ao mesmo tempo: uma não pode apagar o que a outra gravou (o envio condicional do servidor já protege o arquivo; o banco local é um só por origem).
- Sessão vencida (30 dias): token e chave somem do navegador; o banco local fica e o app avisa para entrar de novo.
- Outro site tentando chamar a API com o token: sem CORS, o navegador bloqueia a leitura; os cabeçalhos do app proíbem iframe (`frame-ancestors 'none'`).
- Recursos sem versão web (notificações, widget, atalhos, taxa de quadros, ler QR no desktop): somem da tela no navegador, nunca quebram.

---

### Task 1: O app abre no navegador com o banco local

**Files:**
- Create: `lib/services/app-platform.dart` (`AppPlatform.isAndroid/isLinux/isWeb/isDesktop`, seguros no navegador)
- Modify: todo `Platform.isX` em `lib/` → `AppPlatform.isX`; `lib/main.dart` (no navegador: `databaseFactory = databaseFactoryFfiWeb`; pular notificações, widget, atalhos, displaymode, timezone do sistema → `America/Sao_Paulo`)
- Modify: `lib/services/database/sqlite-database.dart` (`getDatabaseDirectory` no navegador = `'/aupp'`; `createDatabaseSnapshot`/`swapDatabaseFile` por bytes do factory no navegador)
- Create: `web/sqlite3.wasm`, `web/sqflite_sw.js` (`dart run sqflite_common_ffi_web:setup`)
- Test: `test/app_platform_test.dart`

**Interfaces:**
- Produces: `class AppPlatform { static bool get isWeb; isAndroid; isLinux; isDesktop; }`, `SqliteDatabase.databaseBytes() → Future<Uint8List?>`, `SqliteDatabase.replaceWithBytes(Uint8List) → Future<void>`.

- [ ] **Step 1:** Teste `outside the browser it is the real platform` (`AppPlatform.isLinux == Platform.isLinux`, `isWeb == false`) e `database bytes round trip` (grava um lançamento, `databaseBytes()`, apaga, `replaceWithBytes`, o lançamento volta).
- [ ] **Step 2:** Rodar → FAIL. **Step 3:** Implementar. **Step 4:** `flutter test` → PASS; `flutter build web --wasm` → OK; abrir o build num Chrome headless e ver o título e nenhum erro no console.
- [ ] **Step 5: Commit** `feat(web): o app abre no navegador com o banco local`

### Task 2: Sync sem `dart:io`

**Files:**
- Modify: `lib/hybrid_sync/sync-store.dart` (`CloudStore` sobre `http.Client`, mesmo contrato: ETag, 412 → `SyncConflict`, 401/403 → `SyncDenied`, timeouts)
- Create: `lib/hybrid_sync/local-blobs.dart` (`LocalBlobs`: `read(name)`, `write(name, bytes)`, `delete(name)`, `list(prefix)`; arquivos na pasta de suporte fora do navegador; no navegador, bytes no IndexedDB pelo factory do sqlite + índice nas preferências)
- Modify: `lib/hybrid_sync/hybrid-sync.dart` (bases, cópias de segurança e o arquivo a aplicar pelo `LocalBlobs`; o pacote do banco por `SqliteDatabase.databaseBytes`/`replaceWithBytes`)
- Test: `test/hybrid_sync/local_blobs_test.dart`; os testes de sync existentes seguem passando

- [ ] **Step 1:** Teste `blobs: write, read, list by prefix, delete`. **Step 2:** FAIL. **Step 3:** Implementar. **Step 4:** `flutter test test/hybrid_sync` → PASS; suíte → PASS.
- [ ] **Step 5: Commit** `refactor(sync): rede por http e arquivos locais por LocalBlobs, para rodar no navegador`

### Task 3: Entrar no navegador e sair em 30 dias

**Files:**
- Modify: `lib/services/secrets.dart` (no navegador: guarda com a data; `load()` apaga tudo com mais de 30 dias)
- Modify: `lib/dinzo/dinzo-sync-service.dart` (no navegador só a ponte; nunca a chave da Dinzo)
- Test: `test/secrets_expiry_test.dart`

- [ ] **Step 1:** Testes `web secrets older than 30 days are gone` e `the Dinzo key is never kept in the browser` (com `Secrets.webForTesting = true`).
- [ ] **Step 2–4:** FAIL → implementar → PASS.
- [ ] **Step 5: Commit** `feat(web): sessão de 30 dias no navegador; Dinzo só pela ponte`

### Task 4: O Worker serve o app

**Files:**
- Modify: `server/sync/wrangler.jsonc` (`assets: { directory: "../../build/web", not_found_handling: "single-page-application", run_worker_first: ["/v1/*"] }`)
- Modify: `server/sync/src/index.ts` (cabeçalhos de segurança nas páginas: `Content-Security-Policy` com `frame-ancestors 'none'`, `connect-src 'self'`; `Referrer-Policy: no-referrer`; `X-Content-Type-Options: nosniff`)
- Create: `scripts/deploy-web.sh` (lê `private/sync.env`; `flutter build web --wasm --dart-define=AUPP_SERVER=https://$WEB_HOST`; `npx wrangler deploy --domain "$SYNC_HOST" --domain "$WEB_HOST"`)
- Test: `server/sync/test/assets.spec.ts`

- [ ] **Step 1:** Teste `pages carry the security headers` e `the API still needs a token`. **Step 2–4:** FAIL → implementar → PASS (`npx vitest run`).
- [ ] **Step 5: Commit** `feat(servidor): o Worker serve o app web na mesma origem`

### Task 5: Tela sem o que o navegador não tem

**Files:**
- Modify: telas de configurações (notificações, atalhos, widget, pasta do sync, taxa de quadros, backup em arquivo) — escondidas quando `AppPlatform.isWeb`; a tela de sync no navegador só oferece Servidor.
- Test: `test/settings/web_settings_test.dart` (com `AppPlatform.webForTesting = true`)

- [ ] **Step 1–4:** Teste `the browser shows only what works there` → FAIL → implementar → PASS.
- [ ] **Step 5: Commit** `feat(web): só o que funciona no navegador aparece`

### Task 6: No ar

- [ ] `scripts/deploy-web.sh`; abrir no navegador; entrar com um token novo `navegador` (espaços: `eu`, `<dela>`, `dinzo`) e a chave; conferir que puxa o banco, lança à mão sem rede e envia depois. Registrar o token em `private/sync_tokens.txt`.
