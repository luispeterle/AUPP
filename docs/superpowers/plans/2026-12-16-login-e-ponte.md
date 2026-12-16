# Login, ponte das APIs e modo local ou self-hosted — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Entrar com usuário e senha (no navegador e, no modo self-hosted, no computador e no celular), sem digitar token nem chave; e, ligado ao servidor, todas as APIs de fora passam pelo Worker, que guarda as chaves e devolve só o resultado.

**Architecture:** A senha vira, no próprio aparelho, uma chave-mestra (PBKDF2-SHA256, 600 mil rodadas, sal `aupp-login:<usuário>`). Dela saem duas por HMAC: a de autenticação, que vai ao servidor, e a de embrulho, que nunca sai do aparelho e abre a chave de cada banco (guardada no Worker só embrulhada, AES-256-GCM). O login devolve uma sessão (30 dias no navegador, 1 ano nos aparelhos) guardada no R2 pelo hash. A ponte `/v1/ext/<host>/<caminho>` só repassa para uma lista fixa de serviços, põe as chaves (brapi, contato da SEC) e só atende quem tem sessão ou token. No app, um `http.Client` próprio (`http.runWithClient`) desvia para a ponte toda chamada a esses serviços quando há servidor.

**Tech Stack:** Cloudflare Worker + R2 (sessões), pointycastle (PBKDF2, HMAC, AES-GCM), package:http.

**Spec:** pedidos do usuário em 2026-12-16: "se selecionar pra usar domínio, já era, usa do domínio configurado, essas chaves deveriam ficar cloudflare, nunca tocarem na front, quem faz a request é cloudflare, devolve resultado apenas"; "se tá bloqueado por CORS, arruma usando cloudflare"; "na versão wasm cai em login, usuário e senha, um usuário e senha para o dono e outro para a outra pessoa, já com os bancos de cada um"; "na versão pc, um switch versão local ou self hosted, self hosted mesma tela de login, mas aí coloca o endereço também".

## Global Constraints

- O servidor nunca vê a senha nem a chave de embrulho; vê a chave de autenticação (derivada) e guarda só o SHA-256 dela.
- Usuários, chaves embrulhadas, chave da brapi e contato da SEC ficam em segredos do Worker; senhas em `private/web_users.txt`. Nada disso no git.
- A ponte nunca é um proxy aberto: lista fixa de hosts, só GET/POST, sem repassar cabeçalhos do cliente além de Accept e Content-Type.
- Login errado conta no limite de falhas por IP (10 por minuto).
- O navegador nunca cria um banco no servidor: só entra nos que já existem.
- Modo local continua igual: chaves no aparelho (a da brapi passa ao cofre).

## Review Focus

- Senha errada ou usuário inexistente: a mesma resposta e o mesmo tempo nos dois casos.
- Sessão vencida ou apagada no meio do uso: o app volta ao login e mantém o banco local.
- Um host fora da lista na ponte, ou um caminho com `..` ou `@`: 404, nunca uma chamada para fora.
- O computador já configurado com token (modo antigo): continua funcionando.
- Sem rede no login: mensagem clara, nada muda.

---

### Task 1: Worker — login, sessões e ponte

**Files:** `server/sync/src/index.ts`, `server/sync/test/login.spec.ts`, `server/sync/test/ext.spec.ts`, `server/sync/vitest.config.ts`

- `POST /v1/login` `{user, auth, device: "web"|"app"}` → `200 {token, scopes, keys: {space: wrapped}, expires}` ou `401 {error:"denied"}`; `POST /v1/logout` apaga a sessão.
- `scopesOf`: `TOKENS` primeiro; depois `sessions/<sha256(token)>` no R2, se não venceu.
- `/v1/ext/<host>/<caminho>`: hosts permitidos `brapi.dev`, `query1.finance.yahoo.com`, `query2.finance.yahoo.com`, `api.coingecko.com`, `api.kraken.com`, `mempool.space`, `api.bcb.gov.br`, `olinda.bcb.gov.br`, `dados.cvm.gov.br`, `www.rad.cvm.gov.br`, `www.sec.gov`, `data.sec.gov`, `api.openfigi.com`; brapi com `Authorization: Bearer BRAPI_TOKEN`; sec.gov com `User-Agent: SEC_CONTACT`.
- [ ] Testes: login certo devolve token que abre o espaço; senha errada 401; usuário inexistente 401; sessão vencida 401; logout invalida; host fora da lista 404; brapi recebe a chave do servidor e não a do cliente; sem token 401.

### Task 2: Senha → chaves, e os usuários

**Files:** `lib/hybrid_sync/login-crypto.dart`, `tool/web_user.dart`, `test/hybrid_sync/login_crypto_test.dart`

- `LoginKeys.derive(String user, String password) → ({String auth, Uint8List wrap})`; `wrapSpaceKey(Uint8List wrap, String key) → String`; `unwrapSpaceKey(Uint8List wrap, String wrapped) → String`.
- `tool/web_user.dart <usuário> <espaço>=<arquivo da chave>...` lê a senha da entrada padrão e imprime a entrada do `USERS`.
- [ ] Testes: a mesma senha dá as mesmas chaves; outra senha não abre; `auth` e `wrap` diferentes.

### Task 3: App — login e modo local ou self-hosted

**Files:** `lib/hybrid_sync/hybrid-sync.dart` (`login`, `logout`), `lib/hybrid_sync/login-page.dart`, `lib/hybrid_sync/hybrid-sync-page.dart`, `lib/main.dart`
- [ ] Testes (servidor de teste): login entra nos espaços do usuário e puxa os dados; senha errada não muda nada; no navegador, espaço sem arquivo no servidor → erro e nada enviado.

### Task 4: App — tudo pela ponte quando há servidor

**Files:** `lib/services/relay-client.dart`, `lib/main.dart`, os quatro que usam `HttpClient` de `dart:io` (`crypto-view`, `crypto-history`, `benchmark`, `crypto-quote-service`), telas de chave (Dinzo e brapi somem com servidor).
- [ ] Testes: com servidor, chamada à brapi vai para `/v1/ext/brapi.dev/...` com o token e sem a chave local; sem servidor, vai direto.

### Task 5: Usuários reais, deploy e conferência

- [ ] Senhas dos dois usuários em `private/web_users.txt`; `USERS`, `BRAPI_TOKEN`, `SEC_CONTACT` no Worker; deploy; entrar no navegador local e no real.
