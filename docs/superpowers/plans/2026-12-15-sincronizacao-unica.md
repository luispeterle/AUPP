# Um caminho só para os dados: plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** os dois aparelhos ficam com os mesmos dados por um caminho só (o arquivo da pasta), o número da Dinzo passa a ser a única identidade de um lançamento importado, e nada fica parado ou escondido sem o usuário ver.

**Architecture:** toda escrita no banco marca os dados para envio, inclusive as da Dinzo e das recorrências; só as da própria junção não marcam (senão um aparelho reenviaria o que acabou de receber, sem fim). O banco recusa dois lançamentos com o mesmo `dinzo_id` (índice único, esquema 37), e a junção reconhece o mesmo lançamento só por esse número, nunca por valor e data. "Manter" uma remoção da Dinzo fica gravado no próprio lançamento e vale nos dois aparelhos; a revisão de um item não segura a importação do resto.

**Tech Stack:** Flutter/Dart, sqflite (testes com `sqflite_common_ffi`), shared_preferences.

**Spec:** pedido do usuário em 2026-12-15, depois da auditoria:
- "estúpido ter multi formas pra mesma coisa": o que um aparelho importa ou decide chega no outro pelo arquivo.
- "Vc tem o id da dinzo, não há sentido a possibilidade de existir duplicata, apenas id deles deveria ser o que fecha [...] posso ter compras mesmo valor mesmo dia, tipo C6 tag".
- Os dois aparelhos continuam buscando na Dinzo (recomendado; o usuário mandou seguir).
- "como vou confiar num app financeiro que esconde coisa": divergência com a Dinzo tem que ser visível e verificável.

Auditoria de 2026-12-15 (ferramenta `test/tools/dinzo_audit.dart`, histórico inteiro): fora o que era esperado (uma transação nova ainda não importada num aparelho, uma transação que sumiu da Dinzo e foi mantida de propósito, centavos em parceladas), `scripts/check-data.sh` achou dois lançamentos repetidos nos dois aparelhos — a mesma transação da Dinzo em dois registros —, entrados numa junção: cada aparelho tinha criado o seu, e `_alignIds` só compara linhas criadas depois da base nos dois lados.

## Global Constraints

- `SqliteDatabase.version` 36 → 37; `onUpgrade` aceita só 36→37 (o resto continua recusado). Esquema novo já protege `HybridSync.dataCompat`.
- Lançamento sem `dinzo_id` nunca é juntado com outro por conteúdo: dois iguais (mesmo valor, dia, título) são dois.
- Lançamentos com o mesmo `dinzo_id`: fica um. Qual fica é decidido igual nos dois aparelhos: o que tem vínculo (`estimate_link`, `refund_link`, `category_manual = 1`), senão o de menor `id`. As tags dos que saem passam para o que fica.
- Toda limpeza automática registra no `change_log` (ação "Excluiu", aparelho "Atualização do app").
- Textos novos em pt-BR.

## Review Focus

- Duas cobranças iguais no mesmo dia (tag do C6), uma de cada aparelho, sem número da Dinzo: as duas ficam. (Task 2)
- O celular apagou o lançamento X e criou X' com o mesmo número da Dinzo; o PC ainda tem X: depois da junção, um só, no `id` que o outro aparelho conhece. (Task 2)
- A Dinzo devolve a transação mantida com número novo (reemitida): o lançamento mantido é religado, não duplicado. (Task 4)
- Junção que tentaria criar um repetido falha inteira e avisa (`Falhou: …` no histórico), sem gravar nada pela metade. (Task 2)
- Um aparelho só recebe dados e não muda nada: não reenvia o que recebeu. (Task 3)

---

### Task 1: O banco recusa número da Dinzo repetido (esquema 37)

**Files:**
- Modify: `lib/services/database/sqlite-database.dart` (`version` → 37)
- Modify: `lib/services/database/sqlite-migration-service.dart` (`_recordsIndex` vira único; `onUpgrade` 36→37)
- Create: `lib/services/database/dinzo-duplicates.dart`
- Test: `test/database/dinzo_duplicates_test.dart`

**Interfaces:**
- Produces: `Future<int> removeDinzoDuplicates(DatabaseExecutor db, {required String device})` — apaga os repetidos pela regra das Global Constraints, registra cada exclusão no `change_log`, devolve quantos saíram.
- Produces: índice `CREATE UNIQUE INDEX idx_records_dinzo_id ON records(dinzo_id) WHERE dinzo_id IS NOT NULL` (substitui o comum de mesmo nome).

- [ ] **Step 1: Testes que falham** — `test/database/dinzo_duplicates_test.dart`:
  - `keeps the lowest id and moves the tags`: registros 10 e 20 com `dinzo_id 'a'`, tags `{C6}` e `{C6, Crédito}` → sobra 10 com `{C6, Crédito}`; `change_log` tem 1 "Excluiu".
  - `keeps the one with a link`: 10 sem vínculo, 20 com `refund_link` → sobra 20.
  - `never touches records without a dinzo id`: dois `(-7.5, 'C6 Tag', mesmo dia)` sem `dinzo_id` → os dois ficam.
  - `the schema refuses a second record with the same dinzo id`: banco novo, inserir dois com `dinzo_id 'b'` → o segundo lança `DatabaseException` (unique).
  - `upgrades a version 36 database`: cria banco 36 com o índice antigo e um par repetido, abre com 37 → 1 registro, índice único presente.
- [ ] **Step 2:** `flutter test test/database/dinzo_duplicates_test.dart` → FAIL.
- [ ] **Step 3: Implementar.** `onUpgrade(db, 36, 37)`: `removeDinzoDuplicates(db, device: 'Atualização do app')`, `DROP INDEX IF EXISTS idx_records_dinzo_id`, índice único. `onCreate` cria o único. `addRecordsInBatchNoDuplicateCheck` usa `ConflictAlgorithm.ignore` para registro com `dinzo_id` (a Dinzo nunca derruba o lote por um repetido; o log de sync conta só os criados).
- [ ] **Step 4:** testes do Step 1 + `test/dinzo/batch_identical_records_test.dart` → PASS.
- [ ] **Step 5: Commit** `fix(dados): um lançamento por transação da Dinzo, com o banco garantindo`

### Task 2: A junção reconhece o lançamento só pelo número da Dinzo

**Files:**
- Modify: `lib/hybrid_sync/hybrid-sync-merge.dart` (`_alignIds`, `_mergeTable`)
- Test: `test/hybrid_sync/hybrid_sync_merge_test.dart`

**Interfaces:**
- Consumes: índice único da Task 1.

- [ ] **Step 1: Testes que falham** em `hybrid_sync_merge_test.dart`:
  - `same dinzo id under another id here becomes one`: base e local com X(id 5, dinzo 'a'); remoto sem 5 e com 9 (dinzo 'a', valor editado) → local fica só com 5, com o valor do remoto.
  - `remote keeps both: the extra one is not brought`: remoto com 5 e 9 (dinzo 'a') → local só 5.
  - `created here twice over a shared row`: base/remoto com 5 (dinzo 'a'); local criou 12 (dinzo 'a') → 12 sai, fica 5.
  - `two equal hand records are two`: local criou 30 e remoto criou 30, ambos `(-7.5, 'C6 Tag', mesmo dia)` sem dinzo → dois registros (um muda de id).
  - `a merge that would repeat a dinzo id fails whole`: força repetido (remoto com dinzo 'a' em id que a regra não alinha) → `mergeDatabases` lança e o banco local fica como estava.
- [ ] **Step 2:** `flutter test test/hybrid_sync/hybrid_sync_merge_test.dart` → os novos FAIL.
- [ ] **Step 3: Implementar.** Em `records`, identidade = só `_recordIdentity` (`dinzo:` e `rec:`); sem `_content` como alternativa nessa tabela (as outras continuam). Antes do laço de `_mergeTable`, para `records`: linha do remoto criada lá (fora da base) cujo `dinzo_id` existe aqui com outro `id` K → no mapa `r`, passa a ser K (se `r` já tem K, a extra sai do mapa); linha criada aqui (fora da base) cujo `dinzo_id` está em `b` ou `r` com outro `id` → apagada aqui antes de juntar (tags passam para K). A transação inteira continua uma só: repetido que sobrar estoura o índice e nada é gravado.
- [ ] **Step 4:** `flutter test test/hybrid_sync` → PASS.
- [ ] **Step 5: Commit** `fix(sync): a junção reconhece o lançamento só pelo número da Dinzo`

### Task 3: Tudo o que o app grava vai pelo arquivo

**Files:**
- Modify: `lib/services/automatic-writes.dart` (zona da junção)
- Modify: `lib/hybrid_sync/hybrid-sync.dart` (`noteDatabaseWrite`, `_merge`, `startup`)
- Modify: `lib/main.dart:138` (startup na zona da junção)
- Modify: `private/DINZO.md` (seção do sync híbrido: o que substitui "Só o que o usuário mudou é enviado")
- Test: `test/hybrid_sync/hybrid_sync_test.dart`

**Interfaces:**
- Produces: `AutomaticWrites.runMerge<T>(Future<T> Function() body)` e `static bool get merging` — zona própria da junção, também conta como `active` (o `change_log` continua sem registrar escrita automática).

- [ ] **Step 1: Testes que falham** em `hybrid_sync_test.dart`:
  - `an automatic write is sent`: dentro de `AutomaticWrites.run`, `noteDatabaseWrite()` → `hybridSyncDirty` true; `hybridSyncLastEdit` não muda.
  - `the merge's own writes are not sent back`: dentro de `AutomaticWrites.runMerge`, `noteDatabaseWrite()` → `hybridSyncDirty` continua false.
  - `a user write still sets the last edit`: fora das zonas → dirty true e `lastEdit` = agora.
- [ ] **Step 2:** `flutter test test/hybrid_sync/hybrid_sync_test.dart` → FAIL.
- [ ] **Step 3: Implementar.** `noteDatabaseWrite`: sai só se `merging`; marca dirty sempre; `lastEdit` só quando `!active` (o desempate de campo mudado nos dois continua pela edição do usuário). `_merge` e o `startup` de `main.dart` usam `runMerge`. Atualizar `private/DINZO.md`.
- [ ] **Step 4:** `flutter test test/hybrid_sync` → PASS.
- [ ] **Step 5: Commit** `feat(sync): o que o app importa também vai para o outro aparelho`

### Task 4: "Manter" uma remoção da Dinzo fica gravado no lançamento

**Files:**
- Modify: `lib/dinzo/dinzo-sync-engine.dart` (`DinzoLink`, laço "Linked records whose transaction vanished", `_pairReissuedTransactions`)
- Modify: `lib/dinzo/dinzo-sync-service.dart` (`apply`, caso `remove`)
- Test: `test/dinzo/dinzo_sync_engine_test.dart`

**Interfaces:**
- Produces: `DinzoLink(source, applied, {bool kept = false})`, JSON `"kept": true` (ausente = false); `DinzoLink.keep(String? raw) → String?` devolve o mesmo vínculo com `kept`.

- [ ] **Step 1: Testes que falham:**
  - `a kept record whose transaction is gone is not offered again`: registro com vínculo `kept` e transação ausente → nenhum item `remove`; vira `unchanged`.
  - `a kept record is relinked when the transaction comes back reissued`: mesma conta, valor e data ±7 dias, número novo → item `update` para o registro mantido, nenhum `create`.
  - `keeping a removal on apply marks the record`: plano com `remove` desmarcado (transação ausente) aplicado → `dinzo_snapshot` do registro tem `"kept":true`.
  - `the same transaction back with its old id clears nothing`: transação volta com o mesmo número → comparação normal (`unchanged`/`update`).
- [ ] **Step 2:** `flutter test test/dinzo/dinzo_sync_engine_test.dart` → FAIL.
- [ ] **Step 3: Implementar.** No laço de sumidos, o mantido entra como `remove` com `selected: false` e marcado como mantido; `_pairReissuedTransactions` o considera; o que sobrar mantido vira `unchanged`. `apply`: `remove` desmarcado sem `skipReason` grava `DinzoLink.keep` (escrita do usuário: vai pelo arquivo e entra no `change_log`).
- [ ] **Step 4:** `flutter test test/dinzo` → PASS.
- [ ] **Step 5: Commit** `feat(dinzo): manter um lançamento que sumiu da Dinzo vale nos dois aparelhos`

### Task 5: A revisão de um item não segura o resto

**Files:**
- Modify: `lib/dinzo/dinzo-auto-sync.dart` (`_run`)
- Modify: `lib/dinzo/dinzo-sync-engine.dart` (`DinzoSyncPlan`)
- Modify: `lib/dinzo/dinzo-sync-service.dart` (`DinzoPreparedSync.withPlan`)
- Modify: `private/DINZO.md` (seção "Sync automático": muda "não importa nada")
- Test: `test/dinzo/auto_sync_review_test.dart`

**Interfaces:**
- Produces: `DinzoSyncPlan withoutReview()` — o plano sem os itens que `DinzoAutoSync.reviewReasons` conta (conflitos, remoções que pedem revisão, criações/atualizações sem categoria). `DinzoPreparedSync withPlan(DinzoSyncPlan plan)`.

- [ ] **Step 1: Testes que falham** em `auto_sync_review_test.dart`:
  - `what needs no review is applied`: plano com 1 `create` com categoria + 1 `remove` sem transação → `withoutReview()` tem só o `create`.
  - `a conflict is left for the user, untouched`: `conflict` não entra em `withoutReview()` (aplicar desmarcado gravaria "fica o daqui" sem o usuário escolher).
  - `a new one without category waits`: `create` sem categoria fora de `withoutReview()`.
- [ ] **Step 2:** `flutter test test/dinzo/auto_sync_review_test.dart` → FAIL.
- [ ] **Step 3: Implementar.** `_run`: com motivos de revisão, aplica `prepared.withPlan(plan.withoutReview())` e deixa `status` = `needsReview` com a mensagem e o `prepared` inteiro (a tela de revisão mostra o que falta); o log registra os aplicados e os que esperam.
- [ ] **Step 4:** `flutter test test/dinzo` → PASS.
- [ ] **Step 5: Commit** `fix(dinzo): um item para revisar não segura a importação do resto`

### Task 6: Auditoria contra a Dinzo, quando quiser

**Files:**
- Create: `scripts/dinzo-audit.sh` (cópia do banco e preferências numa pasta temporária, roda `test/tools/dinzo_audit.dart`, resume `audit.json`)
- Add: `test/tools/dinzo_audit.dart` (já escrito na auditoria)
- Modify: `CLAUDE.md` (Testes: quando usar; Banco à mão: depois de mexer, `hybridSyncDirty` true para o arquivo levar)

- [ ] **Step 1:** script imprime: transações e lançamentos ligados; por tipo, o que difere (`create`, `remove`, `update`, `conflict`) com data, valor e título; repetidos por `dinzo_id`; dinheiro da Dinzo × soma das carteiras (fora Dinheiro em Papel e Vale).
- [ ] **Step 2:** `scripts/dinzo-audit.sh` no PC → sai o resumo; nada muda em `~/Documents/aupp` (conferir `mtime`).
- [ ] **Step 3: Commit** `chore(dados): auditoria do banco contra a Dinzo`

### Task 7: Subir e conferir nos dados reais

- [ ] **Step 1:** `scripts/check-data.sh` → sem erro de repetido (o esquema 37 limpa a cópia).
- [ ] **Step 2:** instalar no PC (`deploy-linux`) e no celular (build + `adb install`), os dois antes de qualquer sincronização (esquema novo deixa o antigo só leitura).
- [ ] **Step 3:** abrir os dois; conferir no `change_log` as 2 exclusões ("Atualização do app") e que `aupp_sync.enc` foi reenviado; `scripts/dinzo-audit.sh` → só a transação mantida e nada repetido.
- [ ] **Step 4:** usuário ignora uma vez a remoção da transação sumida (fica gravado); sincronização seguinte sem revisão.
