# Servidor de casa, fase 2: o resto do SQL e as preferências — Plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** com a opção do servidor ligada, nenhuma parte do app lê ou grava o banco local: o SQL que ainda está fora de `DatabaseInterface` vai ao servidor, e as preferências portáteis moram no banco de casa.

**Architecture:** o SQL espalhado (Dinzo, dinheiro do dia, divisão de compra, lotes de ativos, visão por pessoa, preferências por espaço) passa por um `CasaSql`, que implementa o `Database` do sqflite e manda cada operação ao servidor (`sql.consultar`, `sql.executar`, `sql.lote`). É ponte: a fase 3 leva a lógica da Dinzo para o Rust e esse SQL some do app. As preferências portáteis ganham uma fachada (`PortablePrefs`): no modo local, as `SharedPreferences` de sempre; no modo servidor, a `space_prefs` do espaço de casa.

**Tech Stack:** o mesmo da fase 1.

**Spec:** `docs/superpowers/specs/2026-12-16-servidor-casa-design.md`

## Global Constraints

- As da fase 1.
- Sem a opção do servidor, nada muda no comportamento do app (os testes de hoje continuam passando sem mexer neles).
- `sql.consultar` só aceita o que o SQLite diz que é leitura (`Statement::readonly`); `sql.executar` e `sql.lote` não gravam no Histórico (o SQL direto de hoje também não grava; quem grava, como `dinzo-duplicates`, insere em `change_log` ele mesmo).
- Transação (`Database.transaction`) no modo servidor: erro claro ("Não disponível com o servidor de casa"); o único uso, `space-split`, recusa nesse modo.

## Review Focus

- **Um lote que falha no meio** (`sql.lote`): nada do lote fica. Teste na Task 1.
- **Escrita mandada como leitura** (`sql.consultar` com `DELETE`): recusada, nada apagado. Teste na Task 1.
- **Preferência mudada em outro aparelho:** o cache de `SpacePrefs` deste se atualiza com o "mudou" de `space_prefs`. Teste na Task 3.
- **Preferência portátil lida vendo o espaço de outra pessoa:** vem do espaço de casa, não do que está na tela. Teste na Task 4.
- **Valores que o sqflite devolve e o JSON não:** blob (nenhum no esquema hoje) vira nulo; decimal redondo chega como `num`. Coberto pela conversão da fase 1.

---

### Task 1: SQL direto no servidor

**Files:** Create `server/casa/src/metodos/sql.rs`; Modify `server/casa/src/metodos/mod.rs`.

**Interfaces:**
- `sql.consultar {sql, args}` → linhas (como `rawQuery`); `Erro::Argumento` se a instrução não for só leitura.
- `sql.executar {sql, args}` → `{"changes": n, "lastId": rowid}`; `mudou` = as tabelas que a instrução grava (`INSERT [OR x] INTO t`, `REPLACE INTO t`, `UPDATE [OR x] t`, `DELETE FROM t`), entre as do esquema.
- `sql.lote {ops: [{sql, args}]}` → lista de `{changes, lastId}`, tudo numa transação.

- [ ] Testes (`cargo test metodos::sql`): `consultar_devolve_linhas`, `consultar_recusa_escrita`, `executar_grava_e_diz_a_tabela`, `lote_e_atomico` (a 2ª operação falha: a 1ª não fica), `tabelas_gravadas_reconhece_as_formas` (função pura `tabelas_gravadas(sql) -> Vec<&'static str>`).
- [ ] Ver falhar, implementar, ver passar, commit `feat(casa): SQL direto do app no servidor (ponte até a fase 3)`.

### Task 2: `CasaSql` no app

**Files:** Create `lib/casa/casa-sql.dart`, `test/casa/casa_server.dart` (sobe o servidor de verdade para os testes: o que hoje está no `setUpAll` da paridade), `test/casa/casa_sql_test.dart`; Modify `test/casa/casa_parity_test.dart` (usa `casa_server.dart`).

**Interfaces:**
- `class CasaSql implements Database` com `CasaSql.forSpace(String space)`, `static CasaSql get current` (segue `Spaces.current`); `rawQuery`, `query` (monta o `SELECT` como o sqflite: `distinct`, `columns`, `where`, `groupBy`, `having`, `orderBy`, `limit`, `offset`), `rawInsert`, `insert` (com `conflictAlgorithm`), `rawUpdate`, `update`, `rawDelete`, `delete`, `execute`, `batch()` (um `Batch` que junta as operações e manda um `sql.lote` no `commit`); o resto (`transaction`, cursores…) lança `UnsupportedError('Não disponível com o servidor de casa')`.
- `Future<Database> spaceSqlDatabase()` e `Database? get spaceOpenHandle`: o `CasaSql` do espaço atual no modo servidor; senão o banco local (`SqliteDatabase.instance.database` / `openHandle`).
- `Future<StartedCasa> startCasaServer({required String dbFile})` em `test/casa/casa_server.dart`, com `StartedCasa { Uri base; String token; Future<void> stop(); }`.

- [ ] Testes contra o servidor de verdade: `query_monta_o_select_como_o_sqflite` (com `where`, `orderBy`, `limit`), `insert_devolve_o_id_e_update_delete_contam`, `batch_vai_num_lote_so`, `transacao_da_erro_claro`.
- [ ] Ver falhar, implementar, ver passar (e a paridade continua passando), commit `feat(casa): CasaSql, o banco do sqflite pelo servidor`.

### Task 3: Quem usava o banco local direto

**Files:** Modify `lib/dinzo/split-payment.dart`, `lib/dinzo/broker-orders.dart`, `lib/dinzo/daily-money.dart`, `lib/dinzo/dinzo-sync-service.dart`, `lib/investments/asset-lots.dart`, `lib/people/person-view.dart`, `lib/people/space-prefs.dart`, `lib/people/space-split.dart`, e quem lê o Histórico (`ChangeLog.read`).

- Cada `(await SqliteDatabase.instance.database)!` → `await spaceSqlDatabase()`; `SqliteDatabase.openHandle` → `spaceOpenHandle`; `SqliteDatabase.instance.addStandaloneTags` → pelo banco do espaço (`CasaDatabase`/`SqliteDatabase`).
- `SpacePrefs`: no modo servidor, `load` lê cada espaço pelo `CasaSql` e um "mudou" com `space_prefs` (ou `*`) relê o espaço.
- `space-split`: no modo servidor, recusa com a mensagem do `UnsupportedError`.

- [ ] Teste `test/casa/casa_space_prefs_test.dart`: `space_prefs_vem_do_servidor_e_se_atualiza` (grava pelo `sql.executar` como outro aparelho; o cache relê).
- [ ] Os testes de hoje desses arquivos continuam passando: `flutter test test/people test/dinzo test/investments/asset_lots_test.dart` (os que existirem).
- [ ] Commit `feat(casa): o SQL fora da camada de banco vai ao servidor no modo casa`.

### Task 4: Preferências portáteis no banco de casa

**Files:** Create `lib/casa/portable-prefs.dart`; Modify os 18 pontos de uso (`dinzo-sync-service`, `daily-money`, `money-accounts`, `people`, `asset-sheet`, `diagram`, `calculator-gate`, `disguise-settings-page`, `dinzo-auto-sync`); Create `scripts/casa-prefs.py` (na virada: copia as preferências portáteis de `shared_preferences.json` para a `space_prefs` do banco de casa).

**Interfaces:**
- `class PortablePrefs` com `static String? getString(String key)`, `static Future<void> setString(String key, String? value)`, `static bool? getBool(String key)`, `static Future<void> setBool(String key, bool value)`: modo local = `ServiceConfig.sharedPreferences`; modo servidor = `SpacePrefs` no espaço de casa (`Spaces.home`), booleano como `"true"`/`"false"`.

- [ ] Teste `test/casa/portable_prefs_test.dart`: `local_le_e_grava_as_shared_preferences`, `servidor_grava_no_espaco_de_casa_mesmo_vendo_outro` (contra o servidor de verdade, com dois espaços).
- [ ] Commit `feat(casa): preferências portáteis no banco de casa`.

## Fim da fase

- [ ] `cargo test` e `flutter test` inteiros.
- [ ] Plano da fase 3 (trabalhos no servidor).
