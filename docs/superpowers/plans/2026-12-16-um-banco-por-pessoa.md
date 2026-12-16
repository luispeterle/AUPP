# Um banco por pessoa: plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** cada pessoa tem o próprio banco ("espaço"), sincronizado com o próprio arquivo no servidor e com a própria chave. Trocar Eu/Ela é abrir o banco da pessoa, sem filtro. Juntos é só leitura e soma os bancos. O app dela tem só o banco dela: sem a chave da Dinzo e sem nada do outro.

**Architecture:** o "espaço ativo" decide qual banco o app usa. `ServiceConfig.database` vira um getter que devolve o banco do espaço da zona atual (`runInSpace`) ou do espaço ativo. Assim, a importação da Dinzo e a sincronização rodam para qualquer espaço em segundo plano, sem trocar a tela. As preferências que são da pessoa (lotes à mão, carteiras do total, carteira de papel, plano de orçamento) passam para uma tabela `space_prefs` dentro do banco dela. As do aparelho e do dono (Dinzo, pessoas, empresas) ficam no `SharedPreferences` e só viajam no arquivo do espaço principal. A importação da Dinzo roda só nos aparelhos que têm a chave dela (os do dono) e grava em cada espaço o que é de cada pessoa. O banco único de hoje é dividido uma vez, de forma determinística, nos espaços.

**Tech Stack:** Flutter/Dart, sqflite (`sqflite_common_ffi` nos testes), `dart:async` `Zone`, Worker da Fase 1.

**Spec:** pedido do usuário em 2026-12-16:
- "um banco entre aspas para cada pessoa, e durante o sync escolhe quem puxa; aí trocar de perfil fica 100% nativo". Escolha: um banco por pessoa; Juntos só leitura.
- "1 banco por pessoa não dependente dela, você já sabe a conta que é dela... nada dependente dela, já está tudo conectado": o banco dela nasce no app do dono, das conexões já marcadas.
- "a parte de segurança tem que ficar muito boa... não pode vazar quanto nós temos de dinheiro".
- Os nomes das pessoas vão nos dados (cadastro de pessoas, que viaja no arquivo do espaço principal), nunca no código. O AUPP limpo não tem nome nenhum.
- Depende do plano `2026-12-16-sincronizacao-cloudflare.md` (servidor, `SyncStore`, `Secrets`, chave por espaço).

## Global Constraints

- Arquivos de banco: o primeiro espaço da instalação usa `movements.db` (o de hoje); os outros, `movements-<espaço>.db`, na mesma pasta.
- Espaço = id da pessoa (`eu`, `p-xxxxxxxx`). No servidor: `<espaço>/aupp_sync.enc` e os backups diários em `<espaço>/`.
- Cada espaço tem a própria chave (`generateSpaceKey`, Fase 1), guardada em `Secrets` como `syncKey` (espaço home, como na Fase 1) e `syncKey@<espaço>` (os outros). O app de uma pessoa só recebe a chave e o token do espaço dela.
- O arquivo de um espaço nunca leva dado de outro: só o banco desse espaço. As preferências do `SharedPreferences` vão só no arquivo do espaço principal do dono (`eu`). Os outros espaços carregam adiante, sem ler nem trocar, o bloco de preferências que já estava no arquivo.
- A Dinzo só é chamada por quem tem acesso a ela: pela ponte do Worker (token com escopo `dinzo`, Fase 1 Task 5) ou pela chave local de hoje. O app dela não tem nenhum dos dois e não importa nada: os dados dela chegam pelo servidor, importados pelos aparelhos do dono.
- Nikos e as outras integrações do dono ficam no `SharedPreferences` do aparelho dele e nunca vão no arquivo de outro espaço.
- Juntos não grava nada em lugar nenhum: o banco combinado é só leitura e nunca é selado nem enviado.
- `SqliteDatabase.version` 38 → 39: tabela `space_prefs(key TEXT PRIMARY KEY, value TEXT)`. A coluna `wallets.person` fica, sem uso.
- A divisão do banco é determinística: os mesmos dados dão os mesmos espaços em qualquer aparelho (mesmos ids). Antes de dividir o banco real, backup em `~/Documents/aupp`.
- Cada banco é local e completo: sem internet, cada pessoa lança e edita no próprio banco; o espaço só marca que tem algo para enviar.
- Testes com pessoas e dados inventados. Textos em pt-BR.

## Review Focus

- **O arquivo dela não contém nada dele:** nem lançamento, nem carteira, nem preferência (`pessoas`, `empresas`, `dinzoConfig`, `budgetPlan`), nem a chave da Dinzo. (Task 3)
- **Dois aparelhos do dono dividem o mesmo banco** e o servidor recebe um espaço dela só, sem lançamento repetido. (Task 4)
- **A Dinzo importa enquanto a tela mostra a outra pessoa:** nada cai no banco errado. (Task 5)
- **Juntos aberto e chega um sync** de qualquer espaço: a tela recarrega, e nada é gravado no banco combinado. (Task 6)
- **App dela sem rede no primeiro uso:** não cria espaço vazio por cima do do servidor. Espera e tenta de novo. (Task 7)

---

### Task 1: Espaços: um banco por pessoa e o espaço da zona

**Files:**
- Create: `lib/people/spaces.dart`
- Modify: `lib/services/database/sqlite-database.dart` (`_db` estático → por espaço; `SqliteDatabase.of(String space)`; `instance` = `of(Spaces.current)`)
- Modify: `lib/services/service-config.dart` (`database` vira getter: `Spaces.together ? CombinedDatabase : SqliteDatabase.instance`, sendo o `CombinedDatabase` da Task 6)
- Modify: `lib/people/people.dart` (`mainPerson` = `Spaces.current`)
- Test: `test/people/spaces_test.dart`

**Interfaces:**
- Produces:
  ```dart
  class Spaces {
    static List<String> get here;            // espaços desta instalação (pref do aparelho `espacosDaInstalacao`); padrão: [People.mainId]
    static Future<void> setHere(List<String> spaces);
    static String get home;                  // here.first
    static String get active;                // o da Visão (pref `pessoaVisao`), sempre um de `here`
    static String get current;               // Zone.current[#auppSpace] ?? active
    static Future<T> runInSpace<T>(String space, Future<T> Function() body);
    static String fileOf(String space);      // 'movements.db' para home, 'movements-<space>.db' para os outros
  }
  ```
- `SqliteDatabase.of(space)` abre e guarda um handle por arquivo. `setDatabaseForTesting(db, {String? space})`.

- [ ] **Step 1: Testes que falham:**
  - `each space has its own database`: um lançamento gravado em `runInSpace('a', …)` não aparece em `runInSpace('b', …)`.
  - `the zone wins over the active space`: com `active == 'a'`, dentro de `runInSpace('b', …)`, `ServiceConfig.database` grava em `b`, e `People.mainPerson == 'b'`.
  - `home keeps the file of today`: `fileOf(home) == 'movements.db'`, `fileOf('p-12345678') == 'movements-p-12345678.db'`.
- [ ] **Step 2:** `flutter test test/people/spaces_test.dart` → FAIL.
- [ ] **Step 3: Implementar.** Quem faz `SqliteDatabase._db` estático passa a usar o handle do espaço corrente.
- [ ] **Step 4:** `flutter test` → PASS (com um só espaço, tudo como antes).
- [ ] **Step 5: Commit** `feat(espaços): um banco por pessoa, escolhido pela zona ou pela Visão`

### Task 2: Preferências da pessoa dentro do banco dela (esquema 39)

**Files:**
- Modify: `lib/services/database/sqlite-migration-service.dart` (`space_prefs`; 38→39 copia do `SharedPreferences` para o banco os valores atuais de `assetLots`, `totalWallets`, `cashWallet` e `budgetPlan`)
- Create: `lib/people/space-prefs.dart`
- Modify: `lib/hybrid_sync/hybrid-sync-merge.dart` (`_Table('space_prefs', key: ['key'])`)
- Modify: `lib/investments/asset-lots.dart`, `lib/services/total-wallets.dart`, `lib/services/cash-wallet.dart`, `lib/budget_plan/budget-plan-service.dart`, `lib/budget_plan/budget-plan.dart`, `lib/records/edit-record-page.dart`, `lib/categories/categories-pick-list.dart` (leem e gravam por `SpacePrefs`)
- Modify: `lib/services/preferences-backup-service.dart` (as quatro chaves saem de `_portableKeys`)
- Test: `test/people/space_prefs_test.dart`

**Interfaces:**
- Produces: `class SpacePrefs { static String? getString(String key); static List<String>? getStringList(String key); static Future<void> setString(String key, String? value); static Future<void> setStringList(String key, List<String>? value); static Future<void> load(); }`, com cache síncrono do espaço corrente, recarregado quando muda o espaço ativo ou chegam dados.
- `AssetLots.all` volta a ser só os lotes do espaço (sai o `PersonView.showsMain`).

- [ ] **Step 1: Testes que falham:**
  - `upgrades 38 to 39 keeping the values`: preferências com `assetLots` e `budgetPlan` → depois do upgrade, `SpacePrefs` devolve os mesmos.
  - `each space has its own lots`: BTC gravado em `a` não aparece em `b`.
  - `space prefs merge like rows`: dois aparelhos mudam chaves diferentes de `space_prefs` → a junção fica com as duas.
- [ ] **Step 2:** `flutter test test/people/space_prefs_test.dart` → FAIL.
- [ ] **Step 3: Implementar.**
- [ ] **Step 4:** `flutter test test/people test/hybrid_sync test/budget_plan test/asset_lots_test.dart test/cash_wallet_test.dart` → PASS.
- [ ] **Step 5: Commit** `feat(espaços): preferências da pessoa no banco dela (esquema 39)`

### Task 3: Uma sincronização por espaço, sem vazar nada entre eles

**Files:**
- Modify: `lib/hybrid_sync/hybrid-sync.dart` (estado por espaço: chaves de preferência `<chave>` para o home e `<chave>@<espaço>` para os outros; pasta de bases `hybrid_sync_base/<espaço>/`; `CloudStore` com o espaço; chave `syncKey@<espaço>`)
- Modify: `lib/hybrid_sync/hybrid-sync-core.dart` (o selado guarda `prefs` à parte do banco)
- Test: `test/hybrid_sync/spaces_sync_test.dart`

**Interfaces:**
- Produces: `HybridSync.check()`/`flush()` rodam para cada espaço de `Spaces.here`, cada um em `runInSpace`. `HybridSync.noteDatabaseWrite()` marca o espaço corrente. `dataArrived`, `conflict` e `incoming` passam a levar o espaço.
- Regra das preferências no selado: espaço `eu` no aparelho do dono → exporta e aplica o `SharedPreferences` portátil, como hoje. Qualquer outro espaço → `prefs` é copiado do último arquivo lido (ou `{}`), nunca lido do `SharedPreferences`, e nunca aplicado.

- [ ] **Step 1: Testes que falham:**
  - `each space syncs with its own file and key`: espaços `eu` e `p-1` num aparelho; o servidor de teste recebe `eu/aupp_sync.enc` e `p-1/aupp_sync.enc`; cada um abre só com a sua chave (com a chave de `eu`, `p-1` não abre).
  - `her file has nothing of his`: depois de enviar, o banco aberto de `p-1` não tem nenhum lançamento nem carteira de `eu`, e o bloco `prefs` não tem `pessoas`, `empresas`, `dinzoConfig`, `budgetPlan` nem `dinzoApiKey`.
  - `a non-home file never touches this device's preferences`: um arquivo de `p-1` com `prefs: {"empresas": "X"}` chega → `SharedPreferences` sem mudança; o próximo envio de `p-1` leva o mesmo `prefs` de volta.
  - `her install, where she is home, applies her own`: um aparelho com `here == ['p-1']` aplica o `prefs` do arquivo dela.
- [ ] **Step 2:** `flutter test test/hybrid_sync/spaces_sync_test.dart` → FAIL.
- [ ] **Step 3: Implementar.**
- [ ] **Step 4:** `flutter test test/hybrid_sync` → PASS.
- [ ] **Step 5: Commit** `feat(sync): um arquivo e uma chave por pessoa; nada de um espaço vai para o outro`

### Task 4: Dividir o banco de hoje nos espaços

**Files:**
- Create: `lib/people/space-split.dart`
- Modify: `lib/main.dart` (antes do `HybridSync.startup`: se o banco home tem carteira com `person` não nulo, divide)
- Test: `test/people/space_split_test.dart`

**Interfaces:**
- Produces: `Future<List<String>> splitIntoSpaces()`. Para cada `person` de carteira, cria `movements-<person>.db` (esquema 39), copia as carteiras dela (com `person` nulo e os mesmos ids), os lançamentos delas, as recorrências delas, as categorias usadas e o `change_log` desses lançamentos. Os Ajustes `livre:ajuste:<person>:AAAA-MM` viram `livre:ajuste:AAAA-MM`. Depois apaga tudo isso do banco home, numa transação. Devolve os espaços criados e os acrescenta a `Spaces.here`. Se o arquivo de destino já existe com essas linhas, não duplica.

- [ ] **Step 1: Testes que falham:**
  - `splits her wallets and records`: home com 2 carteiras de `p-1` (5 lançamentos e 1 Ajuste) e as do dono → `movements-p-1.db` com as 2 carteiras, os 5 lançamentos e o Ajuste `livre:ajuste:2026-12`; home sem nenhum deles; o saldo de cada carteira igual ao de antes.
  - `same data, same result`: dois aparelhos com o mesmo banco → os dois `movements-p-1.db` têm as mesmas linhas e ids (a junção de 3 vias não acha diferença).
  - `twice is once`: chamar de novo não muda nada.
  - `a record moved by hand into his caixinha stays his`: um lançamento de conta dela que está numa carteira do dono fica no home.
- [ ] **Step 2:** `flutter test test/people/space_split_test.dart` → FAIL.
- [ ] **Step 3: Implementar.**
- [ ] **Step 4:** `flutter test test/people` → PASS.
- [ ] **Step 5: Commit** `feat(espaços): o banco de hoje dividido em um por pessoa`

### Task 5: Dinzo grava cada coisa no banco da pessoa

**Files:**
- Modify: `lib/dinzo/dinzo-sync-service.dart`, `lib/dinzo/dinzo-auto-sync.dart` (com acesso à Dinzo — ponte ou chave —, para cada espaço de `here`: `runInSpace(espaço, prepare + apply)` com as transações das contas daquela pessoa)
- Modify: `lib/people/person-sync.dart` (`includes` = dono da conta == `Spaces.current`)
- Modify: `lib/people/other-cards.dart` (guardado em `SpacePrefs` como `outrosCartoes`, para viajar no arquivo dela)
- Create: `lib/people/owner-move.dart` (no lugar de `reassign.dart`/`owner-change.dart`)
- Test: `test/people/dinzo_spaces_test.dart`

**Interfaces:**
- Produces: `Future<int> OwnerMove.connection(String connectionId, String newOwner)`. No espaço do dono antigo, apaga os lançamentos vinculados às contas da conexão (no `change_log`) e marca `dinzoFullSyncPending@<novo>` = true. O próximo sync importa tudo no espaço novo. Devolve quantos saíram.
- Sem a chave da Dinzo (o app dela), `DinzoAutoSync` não roda.

- [ ] **Step 1: Testes que falham:**
  - `each transaction lands in its owner's database`: transações de `a1` (eu) e `a2` (`p-1`) → `a1` no banco home, `a2` no `movements-p-1.db`, com o Ajuste de cada um no próprio banco.
  - `importing hers while his is on screen`: espaço ativo `eu`; a importação de `p-1` roda em `runInSpace` → nada no banco home.
  - `her purchases on his card travel in her file`: compra no cartão dele com final marcado para `p-1` → `outrosCartoes` no `space_prefs` dela; nenhum lançamento no banco dela.
  - `moving a connection empties it from the old owner`: `OwnerMove.connection('c2', 'eu')` → o banco de `p-1` sem os lançamentos de `a2`, e `dinzoFullSyncPending@eu == true`.
  - `no access, no import`: sem `dinzoKey` em `Secrets` e sem token com `dinzo`, `DinzoAutoSync` não faz requisição.
- [ ] **Step 2:** `flutter test test/people/dinzo_spaces_test.dart` → FAIL.
- [ ] **Step 3: Implementar.**
- [ ] **Step 4:** `flutter test test/people test/dinzo` → PASS.
- [ ] **Step 5: Commit** `feat(espaços): a Dinzo grava cada lançamento no banco do dono da conta`

### Task 6: Visão = espaço; Juntos só leitura

**Files:**
- Create: `lib/people/combined-database.dart`
- Modify: `lib/people/person-view.dart` (`set` troca o espaço ativo: `flush` do atual, `SpacePrefs.load`, telas recarregam; `null` liga Juntos)
- Modify: telas com botão de lançar ou editar (Extrato, Carteiras, Início): sem botão em Juntos (`Spaces.together`), e o lançamento abre só para leitura
- Test: `test/people/combined_database_test.dart`

**Interfaces:**
- Produces: `class CombinedDatabase implements DatabaseInterface`, com os métodos de leitura juntando os bancos de `Spaces.here`. Os ids de carteira, lançamento e recorrência do espaço de índice `i` são deslocados em `i * 1000000000`, e as referências (`walletId`, `transferWalletId`) acompanham. Todo método de escrita lança `StateError('Juntos é só para consultar')`.
- `Spaces.together` (bool): a Visão está em Juntos.
- `PersonView.filter` deixa de filtrar (cada banco é de uma pessoa). Fica só a cópia esmaecida do cartão de outra pessoa, que vem de `outrosCartoes`.

- [ ] **Step 1: Testes que falham:**
  - `together reads both, ids apart`: carteira 1 em cada banco → duas carteiras com ids diferentes, e os lançamentos apontando para a carteira certa.
  - `together never writes`: `addRecord` lança `StateError`; os dois arquivos ficam sem mudança.
  - `switching the view switches the database`: `PersonView.set('p-1')` → `ServiceConfig.database` lê do banco de `p-1`; `set('eu')` → do home.
- [ ] **Step 2:** `flutter test test/people/combined_database_test.dart` → FAIL.
- [ ] **Step 3: Implementar.**
- [ ] **Step 4:** `flutter test` → PASS.
- [ ] **Step 5: Commit** `feat(espaços): trocar de pessoa troca de banco; Juntos só para consultar`

### Task 7: Instalação nova: puxa do servidor e escolhe de quem

**Files:**
- Modify: `lib/hybrid_sync/hybrid-sync-page.dart`, `lib/hybrid_sync/hybrid-sync.dart` (depois de `configureServer`: `GET /v1/spaces`; com mais de um, a escolha "Só <nome>… / Todas", só nesse primeiro sync; para cada espaço escolhido, a chave por texto ou QR)
- Modify: `lib/accounts/accounts-page.dart` (só as pessoas de `Spaces.here`; para cada pessoa, "Chave" mostra o QR da chave dela)
- Delete: `lib/people/person-build.dart`, `scripts/build-apk-pessoa.sh`, o item "Esta instalação" e `People.lock`/`OwnerChange.canChangeLock` (substituídos pela escolha de espaços no primeiro sync)
- Test: `test/hybrid_sync/onboarding_test.dart`

**Interfaces:**
- O nome mostrado na escolha vem do arquivo do espaço: o cabeçalho ganha `title` (nome da pessoa) **dentro** da parte cifrada. A escolha só lista o espaço depois que a chave dele abre; antes, mostra o id.
- O app dela: servidor + token + chave dela → `here == ['p-…']`, sem Dinzo, sem a tela de pessoas.

- [ ] **Step 1: Testes que falham:**
  - `a new install with her token sees only her space` (servidor de teste com dois espaços; o token só dá `p-1`) → `here == ['p-1']`, e o banco tem os lançamentos dela.
  - `the choice happens once`: depois do primeiro sync, `configureServer` de novo não muda `here`.
  - `no network at first: no empty space`: servidor fora → nada é enviado; `hybridSyncDirty` continua false até puxar.
- [ ] **Step 2:** `flutter test test/hybrid_sync/onboarding_test.dart` → FAIL.
- [ ] **Step 3: Implementar.**
- [ ] **Step 4:** `flutter test` → PASS.
- [ ] **Step 5: Commit** `feat(espaços): instalação nova puxa do servidor e escolhe de quem é`

### Task 8: Tirar o que ficou sem uso

**Files:**
- Delete: `lib/people/reassign.dart`, `lib/people/owner-change.dart`, `lib/people/view-wallets.dart` (Juntos soma pelo `CombinedDatabase`), os testes deles
- Modify: `lib/people/person-wallets.dart` (sobra `personOf` → `Spaces.current`), `lib/people/person-sync.dart`, `lib/dinzo/daily-money.dart` (sem `person:` nos saldos: o espaço da zona decide), `lib/investments/investments-cache.dart` (`loadForView` = posições do dono do espaço corrente)

- [ ] **Step 1:** Apagar e ajustar; `flutter analyze` sem erro nem aviso novo.
- [ ] **Step 2:** `flutter test` → PASS.
- [ ] **Step 3: Commit** `refactor(espaços): sem o filtro por carteira, que o banco por pessoa dispensa`

### Task 9: No real: dividir, subir e entregar o app dela

Com o usuário, depois do plano da Fase 1 publicado.

- [ ] **Step 1:** Backup do banco e das preferências em `~/Documents/aupp/antes-espacos-AAAAMMDD/`.
- [ ] **Step 2:** `scripts/check-data.sh` numa cópia com o código novo: a divisão cria `movements-<id dela>.db`; a soma das carteiras dos dois bancos = a soma de antes.
- [ ] **Step 3:** No app: em Contas, os nomes das duas pessoas como o usuário pediu (cadastro, não código). Gerar a chave do espaço dela e guardar em `private/`.
- [ ] **Step 4:** Tokens do Worker: o espaço do dono para os aparelhos dele (`["eu","p-…"]`) e um token só com o espaço dela para o celular dela (`["p-…"]`); token de serviço do Access para o celular dela.
- [ ] **Step 5:** Celular dela: APK normal (sem nada embutido) → Servidor, token, Access e a chave dela (QR mostrado no app do dono) → só o banco dela.
- [ ] **Step 6:** `scripts/dinzo-audit.sh` e `scripts/check-data.sh` nos dois bancos; registrar em `private/DINZO.md`.
