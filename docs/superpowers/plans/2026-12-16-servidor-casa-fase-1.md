# Servidor de casa, fase 1: o banco no servidor — Plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** um servidor Rust (`aupp-casa`) no PC de casa que é dono do banco e responde, por uma conexão WebSocket aberta, a todos os métodos de `DatabaseInterface`; e um `CasaDatabase` no Flutter que usa esse servidor no lugar do SQLite local, atrás de uma opção.

**Architecture:** axum 0.8 com WebSocket; um banco SQLite por espaço em `bancos/<espaço>.db`, aberto pelo rusqlite com uma conexão por espaço atrás de um mutex (tudo serializado por espaço, que é o que o banco do app já faz). Cada método do Dart vira um pedido com o mesmo nome; o servidor roda o mesmo SQL que `SqliteDatabase` roda hoje e devolve as linhas no mesmo formato, para os modelos lerem com o `fromMap` de sempre. Depois de cada gravação o servidor empurra `mudou` para os aparelhos daquele espaço.

**Tech Stack:** Rust 1.100, axum 0.8.9 (`ws`), tokio 1.53, rusqlite 0.39 (`bundled`, `preupdate_hook`), serde/serde_json, sha2, base64, flate2, tracing; Flutter com `web_socket_channel` 3 e `archive` 4 (já no pubspec).

**Spec:** `docs/superpowers/specs/2026-12-16-servidor-casa-design.md`

## Global Constraints

- Tudo o que o Luis lê em português: mensagens de erro que chegam à tela, logs do servidor (`tracing`), nomes de serviço e de pasta. Identificadores no código seguem o padrão do repositório (Dart em inglês; o Rust novo pode usar português como o Aratraz).
- Nenhum dado pessoal no git: testes com dados inventados; o esquema de teste é só DDL (`server/casa/tests/esquema_v39.sql`, gerado do banco real com `.schema`, sem linhas).
- Endereço público, segredos e usuários só em `private/` ou `~/Drive/AUPP/segredos/`.
- O servidor escuta só em `127.0.0.1`; porta padrão `7450` (`AUPP_PORTA`); pasta `AUPP_DADOS` (padrão `~/.local/share/aupp-casa`).
- Banco: esquema da versão 39 (`PRAGMA user_version = 39`); o servidor recusa subir com outro número.
- Pragmas de cada banco: `journal_mode=WAL`, `synchronous=NORMAL`, `foreign_keys=ON` só se o app usa hoje (conferir em `sqlite-database.dart` `init`), `cache_size=-65536`, `busy_timeout=5000`.
- Protocolo: pedido `{"id","s","m","a"}`, resposta `{"id","r"}` ou `{"id","e":{"code","msg"}}`, empurrado `{"ev":"mudou","s","t":[tabelas]}`. Resposta com mais de 16 KiB vai em quadro binário com o JSON em gzip; até isso, em quadro de texto.
- Datas nos argumentos: milissegundos UTC (`int`). Números decimais lidos no Dart como `num` e convertidos com `toDouble()`.
- Commits em português, Conventional Commits, sem assinatura de IA. Testes: só os da tarefa enquanto trabalha; a suíte inteira no fim da fase.
- O app de hoje continua funcionando: sem a opção `casa`, nada muda no Flutter.

## Review Focus

- **Dois aparelhos gravando ao mesmo tempo** no mesmo espaço: as duas gravações entram, uma depois da outra, e os dois recebem `mudou`. Teste na Task 3.
- **Conexão cai no meio de um pedido** (túnel, servidor reiniciado): o pedido pendente falha com erro claro ("Sem conexão com o servidor de casa"), o cliente reconecta sozinho e as telas recarregam ao voltar. Teste na Task 10.
- **Sessão vencida ou senha trocada com a conexão aberta:** o servidor fecha com o código 4401 e o app volta para o login, sem ficar tentando para sempre. Testes nas Tasks 2 e 10.
- **Laís pedindo o espaço `eu`:** `{"e":{"code":"negado"}}`, nada lido. Teste na Task 3.
- **Ler todos os lançamentos** (`getAllRecords`, com `dinzo_snapshot`; cerca de 0,6 MB em JSON e 107 KB em gzip no banco real): chega em gzip e cabe no tempo de uma tela. A medida entra na Task 12.

---

### Task 1: O crate, a configuração e os bancos

**Files:**
- Create: `server/casa/Cargo.toml`, `server/casa/src/main.rs`, `server/casa/src/config.rs`, `server/casa/src/bancos.rs`, `server/casa/tests/esquema_v39.sql`, `server/casa/rustfmt.toml` (copiar o do Aratraz: linha até 160)
- Modify: `.gitignore` (`server/casa/target/`)

**Interfaces:**
- Produces:
  - `pub struct Config { pub dados: PathBuf, pub porta: u16 }` com `Config::do_ambiente() -> Config` (lê `AUPP_DADOS`, `AUPP_PORTA`).
  - `pub struct Bancos` com `Bancos::abrir(dados: &Path) -> anyhow::Result<Bancos>` (abre cada `bancos/*.db`; o nome do arquivo sem `.db` é o espaço), `fn espacos(&self) -> Vec<String>`, `fn com<T>(&self, espaco: &str, f: impl FnOnce(&mut Connection) -> rusqlite::Result<T>) -> Result<T, Erro>`.
  - `pub enum Erro { Negado, NaoExiste(String), Banco(rusqlite::Error), Argumento(String) }` com `fn codigo(&self) -> &'static str` (`"negado"`, `"nao_existe"`, `"banco"`, `"argumento"`) e `Display` em português.
  - Rota `GET /v1/health` → `200 ok`.
  - Helper de teste `bancos::teste::banco_vazio(dir: &Path, espaco: &str) -> PathBuf` que cria `bancos/<espaço>.db` a partir de `tests/esquema_v39.sql` com `user_version = 39`.

- [ ] **Step 1: Gerar o esquema de teste sem dados**

Run: `sqlite3 "file:$HOME/Documents/aupp/movements.db?mode=ro" .schema > server/casa/tests/esquema_v39.sql && grep -ci "insert" server/casa/tests/esquema_v39.sql`
Expected: `0`, só `CREATE TABLE`, `CREATE INDEX` e `CREATE TRIGGER`.

- [ ] **Step 2: Escrever os testes que falham** (em `bancos.rs`, `#[cfg(test)]`)

```rust
#[test]
fn abre_cada_espaco_da_pasta() {
    let dir = tempfile::tempdir().unwrap();
    teste::banco_vazio(dir.path(), "eu");
    teste::banco_vazio(dir.path(), "p-teste");
    let b = Bancos::abrir(dir.path()).unwrap();
    assert_eq!(b.espacos(), vec!["eu".to_string(), "p-teste".to_string()]);
}

#[test]
fn recusa_banco_de_outra_versao() {
    let dir = tempfile::tempdir().unwrap();
    let p = teste::banco_vazio(dir.path(), "eu");
    rusqlite::Connection::open(&p).unwrap().pragma_update(None, "user_version", 38).unwrap();
    let e = Bancos::abrir(dir.path()).err().unwrap().to_string();
    assert!(e.contains("versão 38"), "{e}");
}

#[test]
fn espaco_desconhecido_e_nao_existe() {
    let dir = tempfile::tempdir().unwrap();
    teste::banco_vazio(dir.path(), "eu");
    let b = Bancos::abrir(dir.path()).unwrap();
    assert_eq!(b.com("outro", |_| Ok(())).unwrap_err().codigo(), "nao_existe");
}
```

- [ ] **Step 3: Rodar e ver falhar**

Run: `cd server/casa && cargo test bancos`
Expected: FAIL (não compila: `Bancos` não existe).

- [ ] **Step 4: Implementar `Config`, `Bancos`, `Erro`, a rota de saúde e o `main`**

`main` lê `Config`, abre `Bancos`, sobe o axum em `127.0.0.1:porta`, `tracing_subscriber` com `RUST_LOG` (padrão `info`). Os pragmas da seção Global Constraints são aplicados em `abrir`.

- [ ] **Step 5: Rodar e ver passar**

Run: `cd server/casa && cargo test bancos && cargo run -- & sleep 2 && curl -s 127.0.0.1:7450/v1/health; kill %1`
Expected: 3 testes passam; `ok`.

- [ ] **Step 6: Commit**

```bash
git add server/casa .gitignore
git commit -m "feat(casa): servidor Rust com um banco por espaço e rota de saúde"
```

### Task 2: Login e sessões

**Files:**
- Create: `server/casa/src/acesso.rs`
- Modify: `server/casa/src/main.rs` (rota), `server/casa/src/bancos.rs` (abrir também `casa.db`)

**Interfaces:**
- Consumes: `Config`, `Erro`.
- Produces:
  - `casa.db`, tabela `sessoes(hash TEXT PRIMARY KEY, usuario TEXT NOT NULL, escopos TEXT NOT NULL, validade INTEGER NOT NULL, marca TEXT NOT NULL)`.
  - `pub struct Usuarios` lido de `<dados>/usuarios.json` (formato de `private/web_users.json`: `{usuário: {"auth": hex sha256, "scopes": [..], "keys": {..}}}`), relido quando o arquivo muda.
  - `POST /v1/login` com corpo `{"user","auth","device"}`: compara `sha256_hex(auth)` com o guardado em tempo constante; resposta `{"token","scopes","expires"}` (token = 32 bytes aleatórios em base64url; validade 365 dias se `device == "app"`, senão 30); senha errada e usuário que não existe dão a mesma resposta `401 {"error":"denied"}`; 5 falhas em 15 min do mesmo IP (`CF-Connecting-IP`, ou o do socket) dão `429`.
  - `pub fn sessao(&self, token: &str) -> Option<Sessao>` com `pub struct Sessao { pub usuario: String, pub escopos: Vec<String> }`: some quando venceu, quando o usuário saiu de `usuarios.json` ou quando os 16 primeiros caracteres do `auth` mudaram (`marca`); os escopos são os da sessão que o usuário ainda tem hoje (a mesma regra de `session_of` em `server/sync/src/lib.rs`).

- [ ] **Step 1: Escrever os testes que falham** (em `acesso.rs`)

`login_certo_da_token_e_escopos`, `senha_errada_e_usuario_inexistente_dao_o_mesmo_401`, `quinta_falha_seguida_da_429`, `trocar_a_senha_derruba_a_sessao` (reescreve `usuarios.json` com outro `auth` e `sessao(token)` vira `None`), `escopo_tirado_some_da_sessao`. Usuários inventados: `{"teste": {"auth": sha256("abc"), "scopes": ["eu"]}}`.

- [ ] **Step 2: Rodar e ver falhar**

Run: `cd server/casa && cargo test acesso`
Expected: FAIL (não compila).

- [ ] **Step 3: Implementar `acesso.rs` e a rota `POST /v1/login`**

- [ ] **Step 4: Rodar e ver passar**

Run: `cd server/casa && cargo test acesso`
Expected: 5 passam.

- [ ] **Step 5: Commit** — `feat(casa): login e sessões com os mesmos usuários do Worker`

### Task 3: WebSocket, pedidos e o "mudou"

**Files:**
- Create: `server/casa/src/ws.rs`, `server/casa/src/metodos/mod.rs`
- Modify: `server/casa/src/main.rs`

**Interfaces:**
- Consumes: `Bancos::com`, `Usuarios::sessao`, `Erro`.
- Produces:
  - `GET /v1/ws`: exige `Sec-WebSocket-Protocol: aupp, <token>` e responde com o protocolo `aupp`; sem sessão válida, `401` antes do upgrade.
  - Cada quadro de texto é um pedido `{"id": u64, "s": String, "m": String, "a": Value}`; cada pedido roda numa tarefa própria (`spawn_blocking` para o banco), então pedidos do mesmo aparelho andam em paralelo e os de gravação se enfileiram no mutex do espaço.
  - `s` fora de `Sessao::escopos` dá `{"id","e":{"code":"negado","msg":"Sem acesso a este espaço"}}`.
  - Tabela de despacho em `metodos/mod.rs`: `pub fn chamar(con: &mut Connection, m: &str, a: &Value, ctx: &Contexto) -> Result<Resposta, Erro>` com `pub struct Contexto { pub aparelho: String }` (vem de `a["_aparelho"]`, ou `"?"`) e `pub struct Resposta { pub valor: Value, pub mudou: Vec<&'static str> }`; método desconhecido dá `Erro::Argumento("método desconhecido: X")`.
  - Um `tokio::sync::broadcast` por espaço; quando `Resposta::mudou` não é vazio, todos os sockets daquele espaço, inclusive quem pediu, recebem `{"ev":"mudou","s":espaço,"t":[...]}`.
  - Resposta com mais de 16 KiB vai como quadro binário: gzip do mesmo JSON (`flate2`).
  - Ping a cada 30 s; sessão que deixou de valer fecha o socket com o código `4401`.
  - Para testar antes dos métodos reais: métodos `ping` (devolve `"pong"`) e, só em `#[cfg(test)]`, `teste.gravar` (insere em `space_prefs` e diz `mudou: ["space_prefs"]`).

- [ ] **Step 1: Escrever os testes que falham** (`server/casa/tests/ws.rs`, servidor de verdade numa porta livre, cliente `tokio-tungstenite`)

`pedido_ping_responde_pong`, `espaco_fora_do_escopo_e_negado`, `gravacao_manda_mudou_para_os_dois_aparelhos` (dois sockets no mesmo espaço; um grava; os dois recebem `mudou` com `space_prefs`), `duas_gravacoes_ao_mesmo_tempo_entram_as_duas` (20 `teste.gravar` em paralelo de dois sockets; depois as 20 linhas existem), `resposta_grande_vem_em_gzip` (resposta de 20 KiB chega binária e descomprime para o JSON certo), `token_invalido_nao_conecta` (401).

- [ ] **Step 2: Rodar e ver falhar**

Run: `cd server/casa && cargo test --test ws`
Expected: FAIL.

- [ ] **Step 3: Implementar `ws.rs` e o despacho**

- [ ] **Step 4: Rodar e ver passar**

Run: `cd server/casa && cargo test --test ws`
Expected: 6 passam.

- [ ] **Step 5: Commit** — `feat(casa): pedidos pelo WebSocket e aviso de mudança aos aparelhos do espaço`

### Task 4: Histórico gravado pelo servidor

**Files:**
- Create: `server/casa/src/historico.rs`
- Modify: `server/casa/src/metodos/mod.rs` (todo método de gravação roda dentro de `historico::registrando`)

**Interfaces:**
- Consumes: `Contexto`.
- Produces: `pub fn registrando<T>(con: &mut Connection, aparelho: &str, f: impl FnOnce(&Transaction) -> Result<T, Erro>) -> Result<T, Erro>`: abre a transação, liga o `preupdate_hook`, roda `f`, transforma o que o hook pegou em linhas de `change_log` com as regras de `lib/services/database/change-log.dart` (ler o arquivo inteiro: as ações "Criou", "Editou", "Excluiu"; `target` = tabela; o título como `ChangeLog` monta; só os campos que mudaram em `before_values`/`after_values`; `_rowid` e `dinzo_snapshot` fora; mais de 20 linhas numa tabela vira uma entrada de contagem; a poda de `ChangeLog.prune`: 365 dias, mas as últimas 500 ficam) e faz o commit. `change_log` e `sqlite_sequence` nunca são registrados.

- [ ] **Step 1: Escrever os testes que falham** (em `historico.rs`)

`editar_titulo_registra_so_o_titulo` (antes `{"title":"Mercado"}`, depois `{"title":"Feira"}`, ação "Editou", aparelho "Teste"), `criar_e_excluir`, `vinte_e_uma_linhas_viram_contagem`, `dinzo_snapshot_nao_entra`, `erro_no_meio_nao_grava_nada` (o `f` devolve erro: nem a mudança nem o histórico ficam).

- [ ] **Step 2: Rodar e ver falhar** — `cargo test historico` → FAIL.
- [ ] **Step 3: Implementar.**
- [ ] **Step 4: Rodar e ver passar** — `cargo test historico` → 5 passam.
- [ ] **Step 5: Commit** — `feat(casa): o servidor grava o Histórico de cada mudança feita à mão`

### Tasks 5 a 9: Os métodos de `DatabaseInterface`

Cada método de `lib/services/database/database-interface.dart` vira um pedido **com o mesmo nome** (`getAllRecords`, `addRecord`...). O SQL e a lógica são os de `lib/services/database/sqlite-database.dart` para aquele método, portados como estão (mesmas junções, mesma ordem, mesmas checagens de duplicado). Regras comuns:

- **Argumentos:** os parâmetros do Dart por nome; um modelo vai como o seu `toMap()` (`Record` com `tags` como lista); `DateTime` em ms UTC; `CategoryType` pelo `index`.
- **Leituras:** devolvem as linhas exatamente como o `rawQuery` do Dart devolveria (as mesmas colunas e apelidos), para o Dart montar os modelos com o mesmo código de hoje.
- **Gravações:** rodam em `historico::registrando` e dizem em `mudou` as tabelas que tocam. O que cada método faz além do SQL principal (criar a categoria se falta, tags, gatilhos) já está no esquema ou no método do Dart; portar tudo.
- **Fora da fase 1:** os métodos de arquivo e de aparelho (`init`, `reopenReadOnly`, `closeAll`, `getDatabaseDirectory`, `relocateDatabase`, `createDatabaseSnapshot`, `checkDatabaseFile`, `databaseBytes`, `scratch`, `dropScratch`, `replaceWithBytes`, `swapDatabaseFile`, `deleteDemoFiles`) não viram pedido. Quem os chama sai na fase 4.

Cada uma das tasks abaixo segue os mesmos passos:

- [ ] **Step 1:** um teste Rust por método de gravação no módulo, com o efeito no banco (ex.: `addRecord` com tags cria a linha e as 2 tags; `deleteCategory` apaga os lançamentos como o Dart apaga). As leituras são cobertas pela paridade (Task 11).
- [ ] **Step 2:** `cargo test metodos::<módulo>` → FAIL.
- [ ] **Step 3:** portar os métodos e registrar no despacho.
- [ ] **Step 4:** `cargo test metodos::<módulo>` → PASS.
- [ ] **Step 5:** commit `feat(casa): <grupo> no servidor`.

| Task | Módulo (`server/casa/src/metodos/`) | Métodos |
|---|---|---|
| 5 | `categorias.rs` | `getAllCategories`, `getCategoriesByType`, `getCategory`, `addCategory`, `updateCategory`, `deleteCategory`, `archiveCategory`, `resetCategoryOrderIndexes`, `ensureCategory` |
| 6 | `lancamentos.rs` | `getRecordById`, `getAllRecords`, `getCountRecords`, `getAllRecordsInInterval`, `getMatchingRecord`, `getDateTimeFirstRecord`, `suggestedRecordTitles`, `addRecord`, `addRecordsInBatch`, `addRecordsInBatchNoDuplicateCheck`, `updateRecordById`, `deleteRecordById`, `deleteRecordsInBatch`, `updateRecordWalletInBatch`, `duplicateRecordsInBatch`, `getAggregatedRecordsByTagInInterval`, `deleteDatabase` |
| 7 | `tags.rs` | `getTagsForRecord`, `getAllTags`, `getRecentlyUsedTags`, `getAllRecordTagAssociations`, `getMostUsedTagsForCategory`, `addStandaloneTags`, `renameTag`, `deleteTag` |
| 8 | `carteiras.rs` | `getAllWallets`, `getWalletsBalanceAsOf`, `getWalletById`, `getWalletByName`, `addWallet`, `updateWallet`, `deleteWalletAndRecords`, `moveRecordsToWallet`, `archiveWallet`, `setDefaultWallet`, `setPredefinedWallet`, `getPredefinedWallet`, `getDefaultWallet` (com `person`), `resetWalletOrderIndexes` |
| 9 | `recorrentes.rs` | `getRecurrentRecordPatterns`, `getRecurrentRecordPattern`, `addRecurrentRecordPattern`, `updateRecordPatternById`, `deleteRecurrentRecordPatternById`, `deleteFutureRecordsByPatternId`, `getEstimateLinks` |

`deleteDatabase` ("apagar todos os dados") só roda com `a["confirmar"] == "APAGAR"`, senão `Erro::Argumento`.

### Task 10: O cliente no Flutter (`CasaDatabase`)

**Files:**
- Create: `lib/casa/casa-client.dart`, `lib/casa/casa-database.dart`, `lib/services/database/row-models.dart`
- Modify: `lib/services/database/sqlite-database.dart` (usa `row-models.dart`), `lib/people/view-database.dart:23`, `lib/people/combined-database.dart` (ler pelo banco do espaço escolhido, não por `SqliteDatabase.instance` direto), `lib/services/database/reload-on-data-change.dart` (ouvir `CasaClient.changes`)
- Test: `test/casa/casa_client_test.dart`

**Interfaces:**
- Consumes: o protocolo da Task 3; os nomes da Tasks 5 a 9.
- Produces:
  - `class CasaClient` com `static CasaClient? instance`, `CasaClient(Uri server, String Function() token, {WebSocketChannel Function(Uri, List<String>)? connect})`, `Future<Object?> call(String space, String method, Map<String, Object?> args)`, `Stream<CasaChange> get changes` (`class CasaChange { final String space; final Set<String> tables; }`), `ValueListenable<CasaState> get state` (`enum CasaState { connecting, online, offline, signedOut }`), `Future<void> close()`. Reconecta sozinho (2, 5, 15, 30 s). Pedido pendente quando a conexão cai falha com `CasaUnavailable` ("Sem conexão com o servidor de casa"). Fechamento `4401` vira `signedOut` e não reconecta. Quadro binário: `GZipDecoder` do `archive`, depois `jsonDecode`. Todo pedido leva `"_aparelho"`: o mesmo nome que `ChangeLog.device` usa hoje.
  - `class CasaDatabase implements DatabaseInterface` com `CasaDatabase.forSpace(String space)` e `static CasaDatabase get current` (segue `Spaces.current`). Cada método chama `CasaClient.instance!.call(space, '<mesmo nome>', args)` e monta os modelos com `row-models.dart`.
  - `row-models.dart`: `Record recordFromRow(Map<String, Object?> row)`, `Category? categoryFromRow(Map<String, Object?> row)`, `Wallet walletFromRow(Map<String, Object?> row)`, `RecurrentRecordPattern patternFromRow(Map<String, Object?> row)`: o que `SqliteDatabase` faz hoje depois de cada `rawQuery` (ex.: `currentRowMap["category"] = Category.fromNullableMap(...)`), tirado de lá e usado pelos dois.
  - A opção: com `--dart-define=AUPP_CASA=<url>` ou a preferência `casaServidor` preenchida, `ViewDatabase` e `CombinedDatabase` usam `CasaDatabase`; sem ela, `SqliteDatabase` como hoje.

- [ ] **Step 1: Escrever os testes que falham** (`test/casa/casa_client_test.dart`, com um `WebSocketChannel` falso)

`call_devolve_o_r_do_mesmo_id` (dois pedidos respondidos fora de ordem chegam cada um ao seu `Future`), `erro_vira_CasaError_com_codigo`, `resposta_binaria_em_gzip`, `queda_falha_o_pendente_e_reconecta` (o canal fecha; o `Future` pendente falha com `CasaUnavailable`; depois de reconectar, `state` volta a `online`), `fechamento_4401_vira_signedOut_sem_reconectar`, `mudou_chega_em_changes`.

- [ ] **Step 2: Rodar e ver falhar** — `flutter test test/casa/casa_client_test.dart` → FAIL.
- [ ] **Step 3: Implementar `CasaClient`, `row-models.dart` (e trocar `SqliteDatabase` para usá-lo), `CasaDatabase`, a opção e o `ReloadOnDataChange`.**
- [ ] **Step 4: Rodar e ver passar** — `flutter test test/casa/casa_client_test.dart` → 6 passam; e os testes que já usam `SqliteDatabase` para montar modelos: `flutter test test/record_tags_test.dart test/money_model_test.dart test/occurrence_edit_test.dart` → passam.
- [ ] **Step 5: Commit** — `feat(casa): cliente do servidor de casa no app, atrás de uma opção`

### Task 11: Paridade com o banco de hoje

**Files:**
- Create: `test/casa/casa_parity_test.dart`, `test/casa/parity_fixture.dart`

**Interfaces:**
- Consumes: `CasaDatabase`, `SqliteDatabase`, o binário `server/casa/target/debug/aupp-casa`.
- Produces: `Future<void> fillFixture(DatabaseInterface db)`, que cria com dados inventados 4 carteiras (uma arquivada, uma padrão), 12 categorias (com pai e filho, das duas naturezas), 300 lançamentos em 14 meses (com tags, transferências, valores redondos como `100.0` e negativos, títulos nulos, `dinzo_id` e `dinzo_snapshot` em parte deles), 5 recorrentes (uma com fim).

- [ ] **Step 1: Escrever o teste**

O teste compila o servidor (`cargo build --manifest-path server/casa/Cargo.toml`), cria uma pasta temporária com `bancos/eu.db` a partir do esquema da versão 39 e um `usuarios.json` inventado, sobe o servidor numa porta livre e faz login. Depois roda a **mesma sequência** em dois bancos, `SqliteDatabase` local (ffi) e `CasaDatabase`:

1. `fillFixture`;
2. depois de cada um de 15 passos de gravação (editar título, mudar carteira em lote, duplicar em lote, renomear tag, apagar tag, arquivar categoria, mover lançamentos de carteira, apagar carteira com lançamentos, definir padrão e predefinida, reordenar, recorrente nova, editar recorrente, apagar futuros da recorrente, apagar categoria, apagar em lote), compara todas as tabelas dos dois arquivos linha a linha, menos `change_log`;
3. no fim, compara o resultado de **cada método de leitura** da tabela das Tasks 5 a 9 com os mesmos argumentos (intervalos: o mês corrente, um mês sem nada, os 14 meses; `getWalletsBalanceAsOf` em 3 datas).

O `change_log` do lado do servidor tem uma entrada por passo de gravação, com o aparelho do pedido.

- [ ] **Step 2: Rodar**

Run: `flutter test test/casa/casa_parity_test.dart`
Expected: PASS. Cada diferença aparece com o método, os argumentos e a primeira linha diferente.

- [ ] **Step 3: Corrigir no servidor o que diferir até passar.**
- [ ] **Step 4: Commit** — `test(casa): paridade de leitura e gravação entre o banco local e o servidor`

### Task 12: Serviço, túnel e medida real

**Files:**
- Create: `server/casa/systemd/aupp-casa.service`, `server/casa/systemd/aupp-casa-tunel.service`, `scripts/casa-install.sh`, `docs/CASA.md`

**Interfaces:**
- Produces:
  - `scripts/casa-install.sh`: `cargo build --release`, instala em `~/Documents/AuppCasa/aupp-casa`, copia as unidades para `~/.config/systemd/user/`, `systemctl --user daemon-reload` e `restart aupp-casa`. Não toca em `bancos/`.
  - `aupp-casa.service`: `Environment=AUPP_DADOS=%h/.local/share/aupp-casa`, `ExecStart=%h/Documents/AuppCasa/aupp-casa`, `Restart=always`, `RestartSec=5`.
  - `aupp-casa-tunel.service`: `cloudflared tunnel --no-autoupdate run --url http://localhost:7450 aupp-casa`, com o certificado e as credenciais em `~/Drive/AUPP/segredos/cloudflared/`.
  - `docs/CASA.md`: como instalar, onde fica cada coisa, como trocar de máquina; o endereço público aparece como `CASA_HOST`, nunca o real.

- [ ] **Step 1: O Luis cria o túnel** (precisa do navegador, uma vez):

```bash
cloudflared tunnel login              # escolher a zona do domínio do AUPP
cloudflared tunnel create aupp-casa
cloudflared tunnel route dns aupp-casa "$CASA_HOST"
mkdir -p ~/Drive/AUPP/segredos/cloudflared && mv ~/.cloudflared/* ~/Drive/AUPP/segredos/cloudflared/
```

- [ ] **Step 2: Instalar com uma cópia do banco**

Run: `cp ~/Documents/aupp/movements.db ~/.local/share/aupp-casa/bancos/eu.db` (cópia, o original não é tocado), `scripts/casa-install.sh`, `systemctl --user enable --now aupp-casa-tunel`, depois `curl -s "https://$CASA_HOST/v1/health"`.
Expected: `ok`.

- [ ] **Step 3: Medir de fora**

Com o app do computador do notebook (outra rede, ou o celular no 4G pelo app de desenvolvimento) apontado com `AUPP_CASA`, abrir Início, Extrato, Carteiras e Estatísticas e anotar em `docs/CASA.md` o tempo de cada tela (log do `CasaClient`: tempo de cada pedido) e o tamanho de `getAllRecords`.
Expected: nenhuma tela acima de 1 s. O que passar disso vira item da fase 2 (um pedido que traga a tela inteira).

- [ ] **Step 4: Commit** — `feat(casa): serviço do systemd, túnel e instalação do servidor de casa`

---

## Fim da fase

- [ ] `cd server/casa && cargo test` e `flutter test` inteiros passam.
- [ ] O app do computador com `AUPP_CASA` funciona como hoje para tudo feito à mão, com a cópia do banco; sem a opção, igual a antes.
- [ ] Escrever o plano da fase 2 (o resto do SQL e as preferências) a partir do que a fase 1 mostrou.
