# Sincronização pela Cloudflare (sem Syncthing): plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** os aparelhos sincronizam pelo servidor do usuário na Cloudflare em vez da pasta do Syncthing. O arquivo continua o mesmo, criptografado no aparelho, e dois aparelhos gravando ao mesmo tempo nunca perdem nada.

**Architecture:** um Worker (`server/sync/`) guarda arquivos num bucket R2, separados por "espaço" (hoje um só; na Fase 2, um por pessoa). O app lê e grava pelo Worker com um token. Cada escrita leva o `ETag` da última leitura, e o servidor recusa (412) se outro aparelho gravou antes. Nesse caso o app junta e tenta de novo, pelo mesmo caminho de hoje. No app, a pasta e o servidor viram duas implementações de `SyncStore` atrás das 4 funções que `HybridSync` já usa (`_read`, `_write`, `_listNames`, `_delete`).

**Tech Stack:** Cloudflare Workers + R2, TypeScript, `wrangler` (via `npx`), `vitest` + `@cloudflare/vitest-pool-workers`; Flutter/Dart (`dart:io` `HttpClient`, como `lib/dinzo/dinzo-api.dart`).

**Spec:** pedido do usuário em 2026-12-16:
- "parar de depender do Syncthing, server usando Cloudflare". O usuário tem o plano Workers de 5 dólares e o `wrangler`; o domínio do usuário já está na Cloudflare (o endereço fica em `private/sync.env`, fora do git).
- "ao instalar, como vai pedir domínio etc, ele vai conseguir puxar o backup bonitinho". A escolha da pessoa no primeiro sync fica para a Fase 2 (`2026-12-16-um-banco-por-pessoa.md`).
- Web (Flutter wasm) e a ponte para a Dinzo (CORS) ficam para outra etapa.
- "a parte de segurança tem que ficar muito boa... não pode vazar quanto nós temos de dinheiro, foca nisso".
- "se seguir a lógica de fazer a Cloudflare chamar [a Dinzo], nem precisa mais ser configurável pelo app": a chave da Dinzo mora no Worker, e os aparelhos do dono chamam a Dinzo por ele. Nikos continua só do dono, no aparelho dele.

## Modelo de ameaça (o que precisa aguentar)

| Ameaça | Defesa |
|---|---|
| Alguém lê o bucket R2 ou a conta Cloudflare | O servidor só tem arquivos selados com AES-256-GCM, com a chave derivada no aparelho. Sem a chave, o arquivo é ruído. A chave de cada espaço é gerada aleatoriamente (256 bits), não uma senha de gente, então não dá para adivinhar offline. |
| Alguém descobre o endereço e tenta entrar | Token do Worker (256 bits, um por aparelho, guardado só como hash) e o espaço permitido; 10 falhas por minuto por IP e o IP leva 429. O Cloudflare Access na frente fica para depois (opcional): o login do wrangler não cobre o Zero Trust. |
| Alguém pega um token | Não lê nada (os arquivos são selados) e só alcança o espaço dele. Pode tentar apagar ou sobrescrever: o Worker só aceita gravar o backup do dia e só deixa apagar backup com mais de 90 dias, e o app só entra em modo leitura depois de abrir o arquivo com a própria chave. Revoga-se sozinho, sem trocar os outros. |
| O celular ou o computador é lido por outro app ou processo | A chave de sincronização, os tokens e a chave da Dinzo saem do `shared_preferences.json` (texto aberto) para o cofre do sistema (Android Keystore; libsecret no Linux). |
| Alguém pega um aparelho ou o bundle web | A chave da Dinzo, que lê o dinheiro dos dois, não está em aparelho nenhum: é um secret do Worker, e só os tokens do dono com escopo `dinzo` passam pela ponte. |
| Metadados | O cabeçalho legível do arquivo não leva nome do computador (só "Computador" ou "Celular"), nem valores, nem contagem de lançamentos. O servidor vê só tamanho e horário. |
| Servidor devolve um arquivo antigo ou trocado | O GCM autentica o cabeçalho junto com o conteúdo, e a cadeia de revisões (`chain`) recusa voltar no tempo. |

## Global Constraints

- Endereço: `https://<SYNC_HOST>`, com `SYNC_HOST` em `private/sync.env` (o domínio tem o nome do usuário: nunca no git). Custom Domain do Worker `aupp-sync`, aplicado pelo `server/sync/deploy.sh` (lê `private/sync.env` e passa `--domain`). O app recebe o endereço no build (`--dart-define=AUPP_SERVER=https://<SYNC_HOST>` via `private/build.env`) e também aceita digitá-lo, com `workers_dev: false` (sem endereço `*.workers.dev`). Bucket R2 `aupp-sync`: privado, sem acesso público e sem `r2.dev`.
- Sem Cloudflare Access nesta fase (decisão do usuário, 2026-12-16: o login do wrangler não cobre o Zero Trust). O `CloudStore` já aceita os headers do Access (opcionais) para ligar depois sem mudar o app.
- O Worker: sem CORS (nenhum `Access-Control-*`, então navegador nenhum lê); comparação dos tokens em tempo constante; resposta de erro sem detalhe (`{"error":"denied"}`); nunca registra corpo, token nem nome de arquivo em log; limite de 10 falhas de autenticação por IP por minuto (binding `ratelimits`), depois 429.
- Arquivos novos selados com PBKDF2-HMAC-SHA256 de 600.000 iterações, gravadas no arquivo (`iter`). Arquivo sem `iter` = 210.000 (os de hoje continuam abrindo).
- Chave de cada espaço: 32 bytes aleatórios em base32 (52 caracteres), gerada pelo app, mostrada uma vez (texto e QR) e guardada pelo usuário em `private/`. No modo servidor, o app recusa senha com menos de 20 caracteres.
- Segredos no aparelho (chave de sincronização, token do Worker, token do Access, chave da Dinzo) no `flutter_secure_storage`. Se o cofre do sistema não estiver disponível, o app avisa e não liga o modo servidor.
- O servidor nunca recebe senha nem dado aberto: só o arquivo selado (`SealedSnapshot`, já criptografado no aparelho) e os nomes dos arquivos.
- Autenticação: `Authorization: Bearer <token>`. O secret `TOKENS` do Worker guarda um JSON `{ "<sha256 hex do token>": ["<espaço>", ...] }`. Um token fora do JSON recebe 401; um espaço fora da lista do token, 403.
- Espaço desta fase: `eu`. Nomes de espaço e de arquivo seguem `^[a-z0-9][a-z0-9._-]{0,80}$`; fora disso, 400.
- Tokens e chave nunca vão para backup, snapshot, log ou `change_log`.
- Login uma vez só: o token do Worker não expira (só é revogado). O app nunca pede para entrar de novo. Na web (outra etapa), a sessão dura 30 dias.
- O banco continua local e o app funciona inteiro sem internet: lançar, editar e ver. Sem rede, nada é perdido nem bloqueado: fica marcado para enviar (`hybridSyncDirty`) e vai quando a rede volta.
- `TOKENS` aceita o escopo especial `"dinzo"` na lista do token (ex.: `["eu","p-1","dinzo"]`). Só esses tokens usam `/v1/dinzo/*`. A chave da Dinzo é o secret `DINZO_KEY` do Worker.
- Build web (outra etapa): domínio fixado por `--dart-define=AUPP_SERVER=https://...` é permitido; token, chave de espaço ou chave da Dinzo no bundle, nunca.
- A sincronização pela pasta continua existindo (fallback). Ao configurar o servidor, a pasta deixa de ser usada neste aparelho.
- Textos novos em pt-BR, sem rodapé explicativo.
- Serviço novo: entra em `docs/APIS.md` e em `scripts/check_apis.py` (só confere `GET /v1/health`, sem token).
- Commits em pt-BR, Conventional Commits, sem assinatura de IA.

## Review Focus

- **Dois aparelhos enviando juntos.** O segundo recebe 412, junta o que chegou e envia de novo, e nenhum dos dois perde a sua mudança. (Task 3)
- **Sem rede.** Nada é marcado como enviado: `hybridSyncDirty` continua `true` e o próximo `check()` envia. Um lançamento manual feito offline chega ao outro aparelho depois. (Task 3)
- **Token errado ou revogado.** O app mostra "Servidor recusou o acesso", não fica tentando em laço, e nada local se perde. (Task 3)
- **Primeiro aparelho, servidor vazio.** `GET` dá 404, e o primeiro envio usa `If-None-Match: *`. (Task 1, Task 3)
- **Restaurar numa instalação nova** a partir de um backup diário do servidor, como hoje com a pasta. (Task 4)
- **Nenhum valor fora do arquivo selado:** o cabeçalho legível de um arquivo real (cópia do banco) não contém nome de máquina, valor, nem número de lançamentos. (Task 0)

---

### Task 0: Segredos no cofre do sistema, chave forte e cabeçalho sem rastro

**Files:**
- Modify: `pubspec.yaml` (`flutter_secure_storage`)
- Create: `lib/services/secrets.dart`
- Modify: `lib/hybrid_sync/hybrid-sync-core.dart` (`iter` no arquivo selado; 600.000 para novos)
- Modify: `lib/hybrid_sync/hybrid-sync.dart` (`password` e `_deviceName` lidos de `Secrets` / genérico)
- Modify: `lib/dinzo/dinzo-sync-service.dart` (`apiKey`/`setApiKey` via `Secrets`)
- Test: `test/services/secrets_test.dart`, `test/hybrid_sync/sealed_iterations_test.dart`

**Interfaces:**
- Produces: `class Secrets { static Future<String?> read(String name); static Future<void> write(String name, String? value); static Future<void> migrateFromPreferences(); static String? cached(String name); }`. Nomes: `syncKey`, `syncToken`, `accessId`, `accessSecret`, `dinzoKey`. `migrateFromPreferences` move `hybridSyncPassword` e `dinzoApiKey` do `SharedPreferences` para o cofre e apaga as preferências. `cached` serve quem lê de forma síncrona (carregado na abertura do app).
- Produces: `sealSnapshot(..., {int iterations = 600000})` grava `iter`; `SealedSnapshot.parse` lê `iter ?? 210000`.
- Produces: `String generateSpaceKey()`: 32 bytes de `Random.secure()` em base32, sem `=`.
- Cabeçalho: `device` passa a ser só `Computador` ou `Celular`.

- [ ] **Step 1: Testes que falham:**
  - `migrates the password and the Dinzo key out of preferences`: com `FlutterSecureStorage.setMockInitialValues({})`, preferências com as duas chaves → depois de `migrateFromPreferences`, o cofre tem as duas e as preferências não.
  - `new snapshots use 600000 and old ones still open`: um selado com o código de hoje (sem `iter`) abre; um novo tem `iter == 600000` e abre.
  - `a generated key has 256 bits`: 52 caracteres base32; duas chamadas diferentes.
  - `the header says nothing but the kind of device`: o JSON do cabeçalho de um snapshot de um banco de teste com 3 lançamentos não contém o nome da máquina, nem `-10`, nem a palavra `Mercado` (título de um lançamento).
- [ ] **Step 2:** `flutter test test/services/secrets_test.dart test/hybrid_sync/sealed_iterations_test.dart` → FAIL.
- [ ] **Step 3: Implementar.** Linux: `flutter_secure_storage` usa libsecret; se ele lançar ao gravar, `Secrets.available == false` e a tela do servidor mostra "Sem cofre de senhas no sistema" sem ligar.
- [ ] **Step 4:** `flutter test test/services test/hybrid_sync test/dinzo` → PASS.
- [ ] **Step 5: Commit** `feat(segurança): segredos no cofre do sistema e arquivos com 600 mil iterações`

### Task 1: O Worker (arquivos por espaço, com ETag)

**Files:**
- Create: `server/sync/package.json`, `server/sync/wrangler.jsonc`, `server/sync/tsconfig.json`, `server/sync/vitest.config.ts`
- Create: `server/sync/src/index.ts`
- Test: `server/sync/test/index.spec.ts`

**Interfaces (HTTP):**
- `GET /v1/health` → 200 `{"ok":true}`, sem token.
- `GET /v1/spaces` → 200 `{"spaces":["eu", ...]}`: os espaços do token.
- `GET /v1/s/{space}/files` → 200 `{"files":[{"name","size","etag","uploaded"}]}`.
- `GET /v1/s/{space}/files/{name}` → 200 com o corpo e o header `ETag`; 404 se não existe.
- `PUT /v1/s/{space}/files/{name}` (corpo até 50 MB) com `If-Match: <etag>` ou `If-None-Match: *` → 200 com o `ETag` novo; 412 se a condição falha. Sem nenhum dos dois headers → 428.
- `DELETE /v1/s/{space}/files/{name}` → 204.
- Chave no R2: `{space}/{name}`. A condição vai para `R2Bucket.put(key, body, { onlyIf })`; `put` devolver `null` = 412.

- [ ] **Step 1: Testes que falham** em `server/sync/test/index.spec.ts`, com `SELF.fetch` do pool de Workers e `TOKENS = {sha256("tok-a"): ["eu"], sha256("tok-b"): ["outra"]}`:
  - `health needs no token` → 200.
  - `wrong token is 401`, `other space is 403` (`tok-b` em `/v1/s/eu/...`), `bad name is 400` (`../x`).
  - `first write needs If-None-Match` (PUT sem header → 428; com `*` → 200 e ETag; de novo com `*` → 412).
  - `write with a stale etag is 412`: PUT com o ETag de antes de outra escrita → 412; o corpo guardado é o da outra escrita.
  - `read returns body and etag`, `missing is 404`, `list shows the space only` (arquivo de `outra` não aparece para `tok-a`), `delete`.
  - `no CORS`: um `OPTIONS` com `Origin` → nenhum header `Access-Control-*`.
  - `too many failures is 429`: 11 tokens errados seguidos do mesmo IP → o 11º é 429.
  - `errors say nothing`: 401 e 403 têm o mesmo corpo `{"error":"denied"}`.
- [ ] **Step 2:** `cd server/sync && npm install && npx vitest run` → FAIL.
- [ ] **Step 3: Implementar** `src/index.ts`: um `fetch` com roteamento manual; `crypto.subtle.digest('SHA-256', token)` em hex, comparado em tempo constante com cada hash de `TOKENS`. `wrangler.jsonc`: `name: "aupp-sync"`, `workers_dev: false`, `r2_buckets: [{binding: "FILES", bucket_name: "aupp-sync"}]`, `ratelimits: [{name: "AUTH_FAILURES", namespace_id: "1001", simple: {limit: 10, period: 60}}]`, `observability.logs.invocation_logs: false`, `compatibility_date` do dia.
- [ ] **Step 4:** `npx vitest run` → PASS.
- [ ] **Step 5: Commit** `feat(servidor): worker de sincronização na Cloudflare (R2, ETag, token por espaço)`

### Task 2: `SyncStore`: pasta e servidor atrás da mesma interface

**Files:**
- Create: `lib/hybrid_sync/sync-store.dart` (`SyncStore`, `FolderStore`, `CloudStore`, `SyncConflict`, `SyncDenied`)
- Modify: `lib/hybrid_sync/hybrid-sync.dart` (`_read`/`_write`/`_listNames`/`_delete` delegam para `HybridSync.store`)
- Test: `test/hybrid_sync/cloud_store_test.dart`

**Interfaces:**
- Produces:
  ```dart
  abstract class SyncStore {
    Future<({String text, String? etag})?> read(String name);
    Future<String?> write(String name, String text, {String? ifMatch, bool create = false}); // novo etag
    Future<List<String>> list();
    Future<void> delete(String name);
  }
  class SyncConflict implements Exception {}   // 412
  class SyncDenied implements Exception {}     // 401/403
  class CloudStore implements SyncStore { CloudStore(String baseUrl, String token, String space, {String? accessId, String? accessSecret, HttpClient? client}); }  // manda Authorization e os dois headers do Access
  class FolderStore implements SyncStore { FolderStore({required String path, String? uri}); }  // o código de hoje; etag = null
  ```
- `HybridSync.store` (getter): `CloudStore` quando há `hybridSyncServer` e `Secrets.cached('syncToken')`; senão `FolderStore`. `HybridSync.enabled` passa a valer para os dois.

- [ ] **Step 1: Testes que falham** em `cloud_store_test.dart`, com um `HttpServer` local fazendo o papel do Worker (mesmas respostas da Task 1):
  - `reads text and etag`, `missing is null`.
  - `write sends If-Match` (o servidor de teste recebe o header) e devolve o etag novo; `create sends If-None-Match *`.
  - `412 is SyncConflict`, `401 and 403 are SyncDenied`.
  - `lists names`, `deletes`.
- [ ] **Step 2:** `flutter test test/hybrid_sync/cloud_store_test.dart` → FAIL.
- [ ] **Step 3: Implementar.** `FolderStore` recebe o corpo atual das 4 funções sem mudar nada. Testes de `test/hybrid_sync/` continuam com a pasta.
- [ ] **Step 4:** `flutter test test/hybrid_sync/` → PASS.
- [ ] **Step 5: Commit** `refactor(sync): pasta e servidor atrás de SyncStore`

### Task 3: Envio condicional e erros do servidor no `HybridSync`

**Files:**
- Modify: `lib/hybrid_sync/hybrid-sync.dart` (`_remote` guarda o etag lido; `_push` escreve com ele; 412 → nova rodada)
- Test: `test/hybrid_sync/hybrid_sync_cloud_test.dart`

**Interfaces:**
- Consumes: `SyncStore`, `SyncConflict`, `SyncDenied`.
- Produces: `HybridSync._remoteEtag` (último etag lido do arquivo principal); `_push` chama `store.write(fileName, sealed, ifMatch: _remoteEtag, create: _remoteEtag == null)`. Em `SyncConflict`: `hybridSyncDirty` volta a `true` e `_rerun = true` (a próxima rodada lê, junta e envia). Em `SyncDenied`: `_event('Servidor recusou o acesso')`, nenhuma nova tentativa automática até `configure`.

- [ ] **Step 1: Testes que falham** (dois "aparelhos" = dois diretórios de suporte e bancos ffi, como em `test/hybrid_sync/hybrid_sync_test.dart`, contra um `HttpServer` de teste com a semântica da Task 1):
  - `both push at once and nothing is lost`: A e B editam lançamentos diferentes, A envia, B envia com o etag velho → 412 → B junta e envia; no fim A e B têm as duas edições.
  - `offline keeps it dirty`: servidor fora → `hybridSyncDirty == true`, nada no histórico de enviados.
  - `a manual record typed offline arrives later`: A sem rede lança um registro (`addRecord`), a rede volta, `check()` envia, e B recebe o registro.
  - `denied stops`: 401 → evento "Servidor recusou o acesso" e nenhuma segunda requisição.
  - `first device creates`: servidor vazio → o PUT leva `If-None-Match: *`.
- [ ] **Step 2:** `flutter test test/hybrid_sync/hybrid_sync_cloud_test.dart` → FAIL.
- [ ] **Step 3: Implementar.**
- [ ] **Step 4:** `flutter test test/hybrid_sync/` → PASS.
- [ ] **Step 5: Commit** `feat(sync): envio condicional ao servidor; quem chega depois junta e reenvia`

### Task 4: Configurar o servidor e restaurar numa instalação nova

**Files:**
- Modify: `lib/hybrid_sync/hybrid-sync.dart` (`configureServer`)
- Modify: `lib/hybrid_sync/hybrid-sync-page.dart` (escolha "Servidor" / "Pasta" na linha do título; campos servidor, token e senha)
- Modify: `lib/settings/constants/preferences-keys.dart` (`hybridSyncServer`: endereço, do aparelho, fora de `PreferencesBackupService._portableKeys`; token, token do Access e chave ficam em `Secrets`: `syncToken`, `accessId`, `accessSecret`, `syncKey`)
- Test: `test/hybrid_sync/hybrid_sync_cloud_test.dart` (mais casos)

**Interfaces:**
- Produces: `static Future<String?> HybridSync.configureServer({required String url, required String token, required String newPassword})`, no mesmo formato de `configure`. Devolve a mensagem de erro em pt-BR, ou null: "Servidor recusou o token", "Essa senha não abre o arquivo que já está no servidor", "Sem conexão com o servidor".
- A lista de backups (`listBackups`) e `restoreBackup` funcionam iguais com o servidor (passam por `store.list`/`store.read`).

- [ ] **Step 1: Testes que falham:**
  - `configure with a wrong password keeps the old settings`.
  - `a new install pulls the data`: aparelho novo, banco vazio, servidor com o arquivo → depois de `configureServer` + reinício, o banco tem os lançamentos.
  - `backups come from the server`: `listBackups()` lista os diários do servidor; `restoreBackup` aplica.
  - `token and server are not portable`: exportação de preferências sem `hybridSyncServer`, e nenhuma preferência contém o token.
- [ ] **Step 2:** `flutter test test/hybrid_sync/` → FAIL.
- [ ] **Step 3: Implementar** a tela: um `SegmentedButton` "Servidor | Pasta" no título; em Servidor, os campos endereço (preenchido com `AUPP_SERVER` quando o build traz), token e chave, e o botão "Conectar".
- [ ] **Step 4:** `flutter test test/hybrid_sync/` → PASS.
- [ ] **Step 5:** `docs/APIS.md`: linha do servidor de sincronização (`/v1/...`, `server/sync/`, chave = token próprio). `scripts/check_apis.py`: `GET <AUPP_SERVER>/v1/health` (endereço lido de `private/sync.env`) → `fields(("ok",))`.
- [ ] **Step 6: Commit** `feat(sync): configurar o servidor e restaurar dele`

### Task 5: Ponte da Dinzo no Worker (a chave sai dos aparelhos)

**Files:**
- Modify: `server/sync/src/index.ts` (rota `/v1/dinzo/*`)
- Modify: `lib/dinzo/dinzo-api.dart` (`DinzoApi.viaServer(String serverUrl, String token, {accessId, accessSecret})`: base `<server>/v1/dinzo`, sem chave)
- Modify: `lib/dinzo/dinzo-sync-service.dart` e quem cria `DinzoApi(key)` (`DinzoSyncService.api()`: ponte quando o servidor está configurado e o token tem `dinzo`; senão, a chave local de hoje)
- Modify: `lib/dinzo/dinzo-settings-page.dart` (com a ponte ligada, o campo da chave some e aparece "Pela ponte do servidor")
- Test: `server/sync/test/dinzo.spec.ts`, `test/dinzo/dinzo_bridge_test.dart`

**Interfaces:**
- `ANY /v1/dinzo/<caminho>` → o Worker repassa para `https://api.dinzo.com.br/<caminho>` (mesmo método, query e corpo), com `Authorization: Bearer ${DINZO_KEY}`, e devolve status, `Retry-After`, `RateLimit` e o corpo. O `Authorization` do cliente nunca é repassado. Só `/v1/...` e `/mcp` da Dinzo são permitidos; outro caminho → 404.
- Token sem o escopo `dinzo` → 403 `{"error":"denied"}`.
- Depois de ligar a ponte, `Secrets.write('dinzoKey', null)` no aparelho.

- [ ] **Step 1: Testes que falham:**
  - Worker: `forwards with the server key` (um `fetchMock` da Dinzo recebe `Bearer <DINZO_KEY>`, nunca o token do cliente); `needs the dinzo scope` (token só com `["p-1"]` → 403); `only Dinzo paths` (`/v1/dinzo/../x` → 404); `passes rate limit headers back`.
  - App: `the bridge sends no Dinzo key` (servidor de teste recebe `Authorization: Bearer <token do aparelho>` e nenhuma chave `dz_`); `without the bridge the local key works as today`.
- [ ] **Step 2:** `npx vitest run` e `flutter test test/dinzo/dinzo_bridge_test.dart` → FAIL.
- [ ] **Step 3: Implementar.**
- [ ] **Step 4:** os dois → PASS; `flutter test test/dinzo` → PASS.
- [ ] **Step 5:** `docs/APIS.md`: a Dinzo é chamada pelo Worker (`server/sync/`) quando a ponte está ligada.
- [ ] **Step 6: Commit** `feat(servidor): ponte da Dinzo; a chave fica só no Worker`

### Task 6: Publicar e trocar os aparelhos

Sem código novo: implantação, com o usuário.

- [ ] **Step 1:** Login do wrangler (feito em 2026-12-16; `npx wrangler@4.173.1 whoami` lista `workers_scripts`, `workers_routes`, R2).
- [ ] **Step 2:** `npx wrangler r2 bucket create aupp-sync`, depois `server/sync/deploy.sh` → `https://<SYNC_HOST>/v1/health` responde.
- [ ] **Step 3:** Um token do Worker por aparelho (32 bytes aleatórios, base64url), guardados em `private/sync_tokens.txt`; `npx wrangler secret put TOKENS` com `{"<sha256 do PC>":["eu","dinzo"],"<sha256 do celular>":["eu","dinzo"]}`; `npx wrangler secret put DINZO_KEY` (de `private/chave_api_dinzo`). Depois de conferir a ponte nos dois aparelhos, o usuário pode gerar uma chave nova na Dinzo, só para o Worker, e revogar a antiga.
- [ ] **Step 4:** `python3 scripts/check_apis.py` → o servidor aparece OK.
- [ ] **Step 5:** No computador: Configurações → Sincronização → Servidor. O app gera a chave do espaço; o usuário guarda o texto em `private/` → o primeiro envio cria `eu/aupp_sync.enc`. No celular, o mesmo servidor, a chave (QR) e o token do celular → junta. Conferir com `scripts/check-data.sh`. Depois disso o Syncthing pode parar.
- [ ] **Step 6:** Limpeza de texto aberto (com o usuário): `private/` aponta para `~/Drive/AUPP`, que o Syncthing copia para os outros aparelhos, com a chave da Dinzo e 29 cópias do banco em `backups-migracao/`. Propor compactar e cifrar as cópias antigas (com a chave do espaço) ou apagá-las. Nada é apagado sem confirmação.
