# Perfis por pessoa: plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** a mesma assinatura da Dinzo serve duas pessoas. Cada conexão tem um dono. O app do dono mostra Eu, a outra pessoa ou as duas juntas, e a instalação da outra pessoa trabalha sempre só com o que é dela. Os totais deixam de vir prontos da Dinzo e são calculados aqui, por pessoa, a partir dos dados brutos.

**Architecture:** o dono de uma conta da Dinzo sai da conexão a que ela pertence (`/v1/open-finance/connections` lista as contas de cada conexão). Conta sem conexão tem dono escolhido à mão. Toda conta, transação, posição, fatura e assinatura herda o dono pela conta. Carteiras ganham uma coluna `person`: cada pessoa tem a própria Carteira padrão, a própria "Para investir" e o próprio Ajuste mensal. O lançamento da Dinzo cai na carteira padrão do dono da conta, e a Visão (Eu / outra / Juntos) filtra as telas por pessoa. Trocar o dono de uma conexão move os lançamentos que você não mexeu à mão e pode ser desfeito.

**Tech Stack:** Flutter/Dart, sqflite (testes com `sqflite_common_ffi`), shared_preferences.

**Spec:** pedido do usuário em 2026-12-15:
- "ela ver só o dela, eu configuro o app e já era"; "no meu eu posso ver o meu, o dela e nós 2 juntos"; "nas config eu seto pra ver só as coisas dela, aí a instalação dela vai trabalhar só com coisa dela sempre".
- "testar o fluxo de falar que conta A B C D é minha e E F G é dela": no real, com backup, fingindo que um banco seu é dela.
- "não depender das coisas que já vêm calculadas da Dinzo [...] com os dados, é só chegar no mesmo lugar": cada total calculado aqui tem que bater com o da Dinzo, conferido.
- Gestão no botão de pessoa (Contas), unificada com Bancos do dia a dia: "mesma tela nos 2 lugares", conexões, cartões e assinaturas. O que não vem com banco tem dono escolhido nessa tela.
- A instalação dela não entra no Syncthing dele (banco separado; o que os liga é a Dinzo).
- Cartão adicional: "para o dono do cartão aparece normal, com alguma tag pra saber que não foi o dono que comprou; para a outra pessoa aparece esmaecido, tipo a estimativa, pra saber que gastou, mas não saiu da conta da pessoa". Depois: "simplesmente tag com algum ícone pra remeter que é de outra pessoa, na descrição aparece alguma info, não incha o card do extrato".
- Execução: "faça você mesmo, sem subagente; subagente só ao final para revisar, depois que você mesmo já revisou".

Fatos da API (conferidos com a chave em 2026-12-15):
- A conexão (`GET /v1/open-finance/connections`) traz `id`, `connector_name`, `status` e `accounts: [{id, title, type}]`, com os mesmos ids de `/v1/accounts`. Nenhum campo diz o titular.
- `/v1/accounts` traz `card_finals` (lista de finais) nos cartões. A transação traz `card_number`, `holder` e `holder_is_me`. A assinatura traz `account_id`.
- `GET /v1/cards/{id}/bills?from&to` (obrigatórios) devolve `bills: [{due_date, amount, amount_due, amount_is_estimate, status, projected_bill_id, ...}]`. Hoje `overview.next_bills` = essas faturas com vencimento em [hoje, hoje+30] e o mesmo `amount`, e `overview.open_bills_total` = a soma delas (bateu centavo a centavo em 2026-12-15).
- `overview.card_debt` = Σ `balance` dos cartões; `overview.bank_balance` = Σ `balance` das contas `BANK` não arquivadas e sem `exclude_from_totals` (bateu).
- `/v1/investments/snapshots` é buscado e guardado, mas nenhuma tela lê.
- A ferramenta MCP `listar_investimentos` traz `connection {id, connector_name}` por posição.

## Global Constraints

- `SqliteDatabase.version` 37 → 38 (coluna `wallets.person TEXT`, nula). `onUpgrade` aceita só 37→38. O esquema novo já protege `HybridSync.dataCompat`.
- `wallets.person` nulo = a **pessoa principal desta instalação**: a da trava, se a instalação estiver travada; senão a primeira da lista de pessoas. Nada do que já existe muda de dono na migração.
- O Ajuste da pessoa principal mantém o id `livre:ajuste:AAAA-MM`. O de outra pessoa é `livre:ajuste:<personId>:AAAA-MM`.
- Ids de pessoa: o da principal é `eu`; os outros, `p-` + 8 hex aleatórios. O nome é editável e nunca fica no código (o padrão da principal é "Eu").
- Conexão ou conta sem dono marcado é da primeira pessoa da lista (`eu`), nunca da trava. Na instalação travada em outra pessoa, isso a deixa de fora.
- Preferência portátil nova: `pessoas` (JSON) em `PreferencesBackupService._portableKeys`, com validador `_isJsonObject`. Preferências do aparelho (fora de `_portableKeys`): `pessoaDaInstalacao` e `pessoaVisao`.
- Endpoints novos para o app (`/v1/open-finance/connections` lido para dono, `/v1/cards/{id}/bills`) entram em `docs/APIS.md` e `scripts/check_apis.py`.
- Textos novos em pt-BR. Sem notas longas nem rodapés explicativos na tela; controles compactos na linha do título.
- Testes com pessoas e dados inventados ("Ana", "Bruno", bancos e valores de mentira).
- Antes de abrir o banco real com o esquema 38: backup em `~/Documents/aupp`. Depois, `scripts/check-data.sh`.

## Review Focus

- **Conexão nova que ninguém marcou.** No app do dono, vai para a pessoa principal e aparece marcada "nova" na tela de Contas. Na instalação travada, não aparece. (Task 1, Task 3)
- **Os dois com Nubank.** Saldos, Bancos e Investimentos agrupam pela conexão, não pelo nome do banco: o Nubank dele e o dela são dois cartões na tela de bancos. (Task 3, Task 6)
- **Trocar o dono de volta.** O lançamento que você moveu à mão para uma caixinha (carteira ≠ a do snapshot) não é arrastado; os outros voltam, e a soma das carteiras da pessoa principal fica igual à de antes. (Task 4)
- **Cache antigo `dinzo_dashboard.json`** (com `overview`, sem `bills`) abre sem erro e mostra as faturas do `overview` até a próxima busca. (Task 5)
- **Ajuste do mês da outra pessoa** nunca soma nem apaga o Ajuste da principal (ids diferentes; `adjustedSince` olha só os da pessoa pedida). (Task 3)

## Fora do escopo

- Pix entre os dois na visão Juntos aparece como despesa de um e receita do outro (não é casado como transferência).
- Escolha de dia a dia ou investir (`DailyBanks`) continua por nome de banco: se os dois têm Nubank, a escolha vale para os dois.
- Orçamento, Fiscal e carteira AUVP continuam da pessoa principal. Na visão de outra pessoa, o Orçamento só lê os lançamentos dela, sem plano próprio.
- Modo demonstração: só precisa continuar abrindo (formato do cache de faturas).

---

### Task 1: Pessoas, donos e conexões

**Files:**
- Create: `lib/people/people.dart`
- Modify: `lib/dinzo/dinzo-api.dart` (`connections()`; `refreshConnections` reaproveita)
- Modify: `lib/dinzo/dinzo-models.dart` (`DinzoConnection`; `DinzoAccount.cardFinals`)
- Modify: `lib/settings/constants/preferences-keys.dart` (`people = 'pessoas'`, `installationPerson = 'pessoaDaInstalacao'`, `personView = 'pessoaVisao'`)
- Modify: `lib/services/preferences-backup-service.dart` (`pessoas` portátil)
- Test: `test/people/people_test.dart`

**Interfaces:**
- Produces: `class DinzoConnection { final String id; final String? connectorName; final String status; final List<String> accountIds; }` com `fromJson`/`toJson`.
- Produces: `Future<List<DinzoConnection>> DinzoApi.connections()`.
- Produces: `class Person { final String id; String name; }`.
- Produces: `class People` (estático, lê e grava a pref `pessoas` como `{"pessoas":[{id,nome}], "conexoes":{connId: personId}, "contas":{accountId: personId}, "cartoes":{"<accountId>|<final>": personId}, "documentos":{personId:[...]}}`):
  - `static const mainId = 'eu';`
  - `List<Person> get all` (nunca vazio: sem pref = `[Person('eu','Eu')]`)
  - `String get mainPerson` (a trava, se houver; senão `all.first.id`)
  - `String? get locked` / `Future<void> lock(String? personId)` (pref do aparelho `pessoaDaInstalacao`)
  - `Future<Person> add(String name)`, `Future<void> rename(String id, String name)`, `Future<void> remove(String id)` (a principal não sai; contas dela voltam à principal)
  - `Future<void> setConnectionOwner(String connectionId, String personId)`, `Future<void> setAccountOwner(String accountId, String personId)`, `Future<void> setCardUser(String accountId, String cardFinal, String personId)`
  - `String ownerOfAccount(String? accountId)`: conta marcada à mão → dono da conexão que a lista → `all.first.id`
  - `String userOfCard(String accountId, String? cardFinal)`: final marcado → `ownerOfAccount(accountId)`
  - `bool isNew(String connectionId)`: conexão com conta e sem dono marcado
  - `static final changes = ValueNotifier<int>(0)`
- Produces: `class ConnectionsCache { static Future<List<DinzoConnection>> load(); static Future<void> store(List<DinzoConnection>); static List<DinzoConnection> get last; }` (arquivo `dinzo_connections.json` em `DemoMode.supportDirectory()`). `People.ownerOfAccount` lê `ConnectionsCache.last`.

- [ ] **Step 1: Testes que falham** em `test/people/people_test.dart`:
  - `account follows its connection`: conexões `c1:[a1,a2]` e `c2:[a3]`; `setConnectionOwner('c2', ana.id)` → `ownerOfAccount('a3') == ana.id` e `ownerOfAccount('a1') == 'eu'`.
  - `hand-picked account wins`: `a9` sem conexão; `setAccountOwner('a9', ana.id)` → `ana.id`; conta desconhecida → `'eu'`.
  - `locked install makes that person the main one`: `lock(ana.id)` → `mainPerson == ana.id`, mas `ownerOfAccount('a1') == 'eu'` (conexão sem dono marcado é da primeira pessoa da lista, e a instalação da Ana não a vê).
  - `card user defaults to the account owner`: `userOfCard('a1','1234') == 'eu'`; após `setCardUser('a1','1234', ana.id)` → `ana.id`; final `'9999'` continua `'eu'`.
  - `removing a person gives her accounts back`: `remove(ana.id)` → `ownerOfAccount('a3') == 'eu'`; `remove('eu')` lança `StateError`.
  - `is new until it has an owner`: `isNew('c1') == true`; após `setConnectionOwner('c1','eu')` → `false`; conexão sem contas → `false`.
  - `connection json`: `DinzoConnection.fromJson` com `accounts: [{id:'a1',title:'X',type:'BANK'}]` → `accountIds == ['a1']`; `connector_name` nulo aceito.
  - `pessoas is portable, the lock is not`: `PreferencesBackupService.exportPreferences` com as três prefs → tem `pessoas`, não tem `pessoaDaInstalacao` nem `pessoaVisao`.
- [ ] **Step 2:** `flutter test test/people/people_test.dart` → FAIL (arquivo não existe).
- [ ] **Step 3: Implementar** `People`, `Person`, `ConnectionsCache`, `DinzoConnection`, `DinzoApi.connections()`, `DinzoAccount.cardFinals` (`List<String>`, de `card_finals`, vazio se nulo). `refreshConnections` passa a usar `connections()`.
- [ ] **Step 4:** `flutter test test/people/people_test.dart` → PASS.
- [ ] **Step 5: Commit** `feat(pessoas): dono de cada conexão da Dinzo`

### Task 2: Carteiras com dono (esquema 38)

**Files:**
- Modify: `lib/models/wallet.dart` (`String? person`; `toMap`/`fromMap` com `person`)
- Modify: `lib/services/database/sqlite-migration-service.dart` (coluna no `CREATE TABLE wallets`; `onUpgrade` 37→38: `ALTER TABLE wallets ADD COLUMN person TEXT`)
- Modify: `lib/services/database/sqlite-database.dart` (`version` → 38; `getDefaultWallet`)
- Modify: `lib/services/database/database-interface.dart`
- Create: `lib/people/person-wallets.dart`
- Test: `test/people/person_wallets_test.dart`

**Interfaces:**
- Consumes: `People.mainPerson`, `People.mainId`.
- Produces: `Future<Wallet?> DatabaseInterface.getDefaultWallet({String? person})`. Sem `person` (ou com a principal) = a carteira `is_default = 1` de hoje. Com outra pessoa = a carteira `kind = 'normal'` com `person = <id>` e `is_predefined = 1`.
- Produces: `class PersonWallets { static String personOf(Wallet w); static Future<Wallet> defaultOf(String personId); static Future<Wallet?> toInvestOf(String personId); static Future<Wallet> ensure(String personId); }`. `ensure` cria, para quem não é a principal, "Carteira de <nome>" (padrão, `is_predefined = 1`) e "Para investir de <nome>" (`WalletKind.toInvest`), ambas com `person`. Devolve a padrão.
- Invariante: `Wallet.person == null` ⇔ pessoa principal; `PersonWallets.personOf` nunca devolve nulo.

- [ ] **Step 1: Testes que falham** em `test/people/person_wallets_test.dart`:
  - `upgrades a version 37 database`: banco 37 com 3 carteiras → abre em 38, coluna `person` existe, todas nulas, saldos iguais.
  - `each person has her own default wallet`: `ensure(ana.id)` duas vezes → uma só "Carteira de Ana"; `getDefaultWallet(person: ana.id)` é ela; `getDefaultWallet()` continua a de antes.
  - `to invest per person`: `toInvestOf('eu')` é a "Para investir" que já existia; `toInvestOf(ana.id)` é a nova.
  - `personOf`: carteira com `person` nulo → `'eu'`; com `ana.id` → `ana.id`; com a instalação travada em `ana.id`, nulo → `ana.id`.
- [ ] **Step 2:** `flutter test test/people/person_wallets_test.dart` → FAIL.
- [ ] **Step 3: Implementar.** `onCreate` com a coluna; `onUpgrade(db, 37, 38)`. `TotalWallets.includes` não muda.
- [ ] **Step 4:** testes do Step 1 + `test/database/` + `test/hybrid_sync/` → PASS (a junção de 3 vias trata a coluna nova como campo comum da linha).
- [ ] **Step 5: Commit** `feat(pessoas): carteiras com dono (esquema 38)`

### Task 3: Sincronização e dinheiro por pessoa

**Files:**
- Modify: `lib/dinzo/dinzo-sync-engine.dart` (carteira do lançamento pelo dono da conta; trava; aportes)
- Modify: `lib/dinzo/dinzo-sync-service.dart` (`prepare`: busca e guarda as conexões, monta os mapas por pessoa; `apply`: `reconcile` por pessoa)
- Modify: `lib/dinzo/daily-money.dart` (`balances`, `reconcile`, `_adjust`, `adjustedSince`, `toInvestWalletId`, `refreshFromCache` por pessoa)
- Modify: `lib/investments/investments-cache.dart` (`investmentConnectors` → conexão por posição)
- Modify: `lib/dinzo/dinzo-api.dart` (`investmentConnectors` devolve `Map<String, ({String connectionId, String connector})>`)
- Test: `test/people/person_sync_test.dart`

**Interfaces:**
- Consumes: `People.ownerOfAccount`, `People.locked`, `PersonWallets.ensure/defaultOf/toInvestOf`, `ConnectionsCache`.
- Produces: `DinzoSyncEngine` recebe `Map<String, int> defaultWalletOf` e `Map<String, int?> toInvestWalletOf` (por pessoa) e `String Function(String? accountId) ownerOf` no lugar de `defaultWalletId`/`toInvestWalletId`. A carteira de cada item é `defaultWalletOf[ownerOf(tx.accountId)]`.
- Produces: com `People.locked != null`, `DinzoSyncEngine.plan` ignora as transações de contas cujo dono ≠ a trava. Remoção de lançamento vinculado a conta de outro dono não é proposta.
- Produces: `DinzoInvestment.connectionId` (`String?`), preenchido por `InvestmentsCache.withBrokers`. `People.ownerOfPosition(DinzoInvestment)`: dono da conexão, ou a principal se nulo.
- Produces: `DailyMoney.balances(accounts, investments, {String? person})`: com `person`, só contas e posições daquele dono. `DailyMoney.reconcile(double money, {required String person, double? spendable, DateTime? now})`. `DailyMoney.adjustedSince({String? person})`. `DailyMoney.adjustmentId(String person, DateTime month)` → `livre:ajuste:AAAA-MM` para a principal, `livre:ajuste:<id>:AAAA-MM` para as outras.
- Produces: `DailyMoney.inTransit` e `rememberSent` guardam e filtram o dono (`MoneyOnTheWay.person`, JSON `person`, ausente = principal).

- [ ] **Step 1: Testes que falham** em `test/people/person_sync_test.dart` (engine e `DailyMoney` com banco ffi, como em `test/dinzo/dinzo_sync_engine_test.dart`):
  - `a transaction lands in its owner's wallet`: conexões `c1:[a1]` (eu) e `c2:[a2]` (Ana); transações em `a1` e `a2` → itens `create` com carteira `defaultWalletOf['eu']` e `defaultWalletOf[ana]`.
  - `a locked install only sees its person`: `lock(ana.id)` → o plano só tem a transação de `a2`; o lançamento vinculado a `a1` que já existe não vira `remove`.
  - `money per person`: contas `a1` 1.000 e `a2` 300, cartão `a3` (c2) 100 → `balances(person:'eu').money == 1000`, `balances(person: ana).money == 200`, sem `person` == 1200.
  - `two people with the same bank`: `c1` e `c2` com `connector_name: 'Nubank'` → saldos separados por pessoa (nada somado pelo nome).
  - `adjustments never mix`: `reconcile(50, person: ana)` e `reconcile(80, person:'eu')` no mesmo mês → dois Ajustes, ids `livre:ajuste:<ana>:2026-12` e `livre:ajuste:2026-12`; `adjustedSince(person:'eu')` ignora o da Ana.
  - `the first sync of a new person`: com `spendable`, a carteira padrão da Ana começa em contas − cartões dela, e a "Para investir de Ana" no resto. As carteiras da principal não mudam.
- [ ] **Step 2:** `flutter test test/people/person_sync_test.dart` → FAIL.
- [ ] **Step 3: Implementar.** `prepare` chama `api.connections()` e `ConnectionsCache.store`. Para cada pessoa com conta, `PersonWallets.ensure` antes do plano. `apply` chama `reconcile` uma vez por pessoa com conta (na trava, só a trava). O primeiro sync de uma pessoa (sem nenhum lançamento dela vinculado) passa `spendable`.
- [ ] **Step 4:** testes do Step 1 + `test/dinzo/` inteiro → PASS (sem pref `pessoas`, tudo se comporta como hoje).
- [ ] **Step 5: Commit** `feat(pessoas): cada lançamento e cada Ajuste na carteira do dono`

### Task 4: Trocar o dono sem perder nada

**Files:**
- Create: `lib/people/reassign.dart`
- Test: `test/people/reassign_test.dart`

**Interfaces:**
- Consumes: `People.ownerOfAccount`, `PersonWallets.defaultOf/ensure`, `DinzoSnapshot` (`walletId`, `accountId`), `ChangeLog`, `DailyMoney.refreshFromCache`.
- Produces: `Future<int> reassignOwners(Database db)`. Para cada lançamento com `dinzo_snapshot` cuja conta tem agora outro dono: se `record.wallet_id == snapshot.walletId` e essa carteira é a padrão do dono anterior, move para a padrão do novo dono e grava o `snapshot` com o novo `w`. Senão, não mexe (você moveu à mão). Cada movido entra no `change_log` (ação "Editou", aparelho "Dono da conta"). Devolve quantos moveu. As telas chamam depois de `setConnectionOwner`/`setAccountOwner`, seguido de `DailyMoney.refreshFromCache()`.

- [ ] **Step 1: Testes que falham** em `test/people/reassign_test.dart`:
  - `moves what the sync put there`: 3 lançamentos de `a2` na padrão da principal; `setConnectionOwner('c2', ana)` + `reassignOwners` → 3 na "Carteira de Ana"; o `snapshot.w` acompanha; o `change_log` tem 3.
  - `keeps what you moved by hand`: 1 dos 3 está na "Caixinha Viagem" → continua lá.
  - `back and forth leaves it as it was`: marcar Ana e depois a principal → mesmas carteiras e mesmo saldo da principal de antes; o próximo plano do engine não propõe `update` para eles.
  - `transfers keep their other side`: lançamento de transferência (`transfer_wallet_id`) vindo da Dinzo → só `wallet_id` muda.
- [ ] **Step 2:** `flutter test test/people/reassign_test.dart` → FAIL.
- [ ] **Step 3: Implementar** numa transação só, com `AutomaticWrites.run` (marca a sincronização entre aparelhos como pendente, como as outras escritas do app).
- [ ] **Step 4:** `flutter test test/people/` → PASS.
- [ ] **Step 5: Commit** `feat(pessoas): trocar o dono de uma conexão leva os lançamentos junto`

### Task 5: Totais calculados aqui, conferidos com os da Dinzo

**Files:**
- Modify: `lib/dinzo/dinzo-api.dart` (`cardBills`; tirar `investmentSnapshots`)
- Modify: `lib/dashboard/dashboard-data.dart` (`bills` por cartão no lugar de `overview`; filtros por pessoa)
- Modify: `lib/dinzo/dinzo-sync-service.dart`, `lib/investments/investments-cache.dart` (sem `history`; `income` com dono por posição)
- Modify: `lib/demo/demo-data.dart` (gera `bills` no formato novo)
- Modify: `test/tools/dinzo_audit.dart` (seção "Totais")
- Modify: `docs/APIS.md`, `scripts/check_apis.py`
- Test: `test/dashboard/computed_totals_test.dart`

**Interfaces:**
- Produces: `Future<List<Map<String, dynamic>>> DinzoApi.cardBills(String cardId, DateTime from, DateTime to)` → a lista `bills`.
- Produces: `DashboardData` guarda `Map<String, List<Map<String, dynamic>>> bills` (cartão → faturas de hoje a hoje+30) e não guarda mais `overview` nem `me`. `fromJson` de um cache antigo (com `overview`, sem `bills`) monta `bills` a partir de `overview.next_bills`.
- Produces: `List<UpcomingBill> DashboardData.upcomingBills({String? person})`: faturas com `due_date` em [hoje, hoje+30] e `amount_due > 0`, valor `amount`, só dos cartões daquela pessoa (sem `person` = todas). `double openBillsTotal({String? person})` = a soma delas. `List<ActiveSubscription> activeSubscriptions({String? person})`: filtra por `People.ownerOfAccount(account_id)`.
- Produces: `class ComputedTotals { static double cardDebt(List<DinzoAccount>); static double bankBalance(List<DinzoAccount>); }` (regras dos fatos da API), usado pela auditoria.
- Produces: na auditoria, um bloco `totais` no `audit.json`: para `open_bills_total`, `next_bills` (por cartão e vencimento), `card_debt` e `bank_balance`, o valor da Dinzo, o calculado aqui e `bate: true/false`.
- A saudação do Início usa `People` (nome da trava, ou da pessoa da Visão; em Juntos, sem nome).

- [ ] **Step 1: Testes que falham** em `test/dashboard/computed_totals_test.dart` (dados inventados):
  - `bills match what the overview would say`: dois cartões, faturas `{due:+5d, amount:1375.36, amount_due:1375.36}` e `{due:+5d, amount:1353.36, ...}`, uma fatura vencida e uma com `amount_due: 0` → `upcomingBills()` tem 2, `openBillsTotal() == 2728.72`.
  - `bills per person`: cartão de `c2` (Ana) → `openBillsTotal(person: ana) == 1353.36`, `openBillsTotal(person: 'eu') == 1375.36`.
  - `old cache still opens`: JSON com `overview.next_bills` e sem `bills` → mesmas `upcomingBills()` de antes.
  - `card debt and bank balance`: contas inventadas (uma `exclude_from_totals`, uma arquivada) → `ComputedTotals` igual à soma esperada.
  - `subscriptions per person`: assinatura com `account_id` do cartão da Ana só aparece para Ana e em Juntos.
- [ ] **Step 2:** `flutter test test/dashboard/computed_totals_test.dart` → FAIL.
- [ ] **Step 3: Implementar.** `DashboardCache.refresh` busca `accountsRaw`, `cardBills` de cada cartão não arquivado e `subscriptions`. `/v1/overview`, `/v1/me` e `/v1/investments/snapshots` saem do app (a auditoria continua lendo `overview` para comparar). Atualizar `docs/APIS.md` (linha da Dinzo: `/v1/open-finance/connections`, `/v1/cards/{id}/bills`) e `scripts/check_apis.py`.
- [ ] **Step 4:** testes do Step 1 + `flutter test test/dinzo/` → PASS.
- [ ] **Step 5: Conferir no real (só leitura):** `scripts/dinzo-audit.sh` → no `audit.json`, `totais.*.bate == true` nos quatro.
- [ ] **Step 6: Commit** `feat(dinzo): faturas e totais calculados no app, por pessoa`

### Task 6: Visão Eu, outra pessoa ou Juntos nas telas

**Files:**
- Create: `lib/people/person-view.dart`
- Modify: os pontos que hoje chamam `MoneyAccounts.shown`/`withoutTransfers`: `lib/records/controllers/tab_records_controller.dart`, `lib/dashboard/dashboard-page.dart`, `lib/budget_plan/budget-plan-service.dart`, `lib/services/home-widget-service.dart`, `lib/investments/diagram-page.dart`, `lib/investments/money-purpose-card.dart`, `lib/fiscal/fiscal-estimates.dart`
- Modify: `lib/wallets/wallets-tab-page.dart` (só as carteiras da Visão), `lib/wallets/bank-balances-page.dart` (agrupa por conexão; só as da Visão), `lib/investments/investments-page.dart` e `lib/investments/portfolio-tab.dart` (posições da Visão)
- Test: `test/people/person_view_test.dart`

**Interfaces:**
- Consumes: `People`, `PersonWallets.personOf`, `DinzoSnapshot.accountId`.
- Produces: `class PersonView { static String? get current; static Future<void> set(String? personId); static final changes = ValueNotifier<int>(0); static String personOfRecord(Record r, Map<int, Wallet> wallets); static List<T> filter<T extends Record?>(List<T> records, Map<int, Wallet> wallets); static bool includesWallet(Wallet w); static bool includesAccount(String? accountId); }`.
  - `current`: na instalação travada, sempre a trava. Fora dela, a pref do aparelho `pessoaVisao`, e nulo = Juntos. Ainda sem pref, é a principal.
  - `personOfRecord`: lançamento com snapshot e `accountId` → `People.ownerOfAccount`; senão o dono da carteira (`PersonWallets.personOf`).
  - `filter`: com `current` nulo devolve tudo. É aplicado antes de `MoneyAccounts.shown` em cada ponto da lista de arquivos.
- Os `ValueListenableBuilder` que hoje escutam `MoneyAccounts.changes` passam a escutar também `PersonView.changes`.

- [ ] **Step 1: Testes que falham** em `test/people/person_view_test.dart`:
  - `filters by account owner`: lançamentos de `a1` (eu) e `a2` (Ana) e um manual na "Carteira de Ana" → `set(ana)` → 2 (o de `a2` e o manual); `set('eu')` → 1; `set(null)` → 3.
  - `locked install ignores the saved view`: `lock(ana)` e `pessoaVisao = 'eu'` → `current == ana`.
  - `wallets of the view`: `includesWallet` só da pessoa; Juntos inclui todas.
  - `default view is the main person`: sem pref → `current == 'eu'`.
- [ ] **Step 2:** `flutter test test/people/person_view_test.dart` → FAIL.
- [ ] **Step 3: Implementar** `PersonView` e aplicar nos pontos da lista. `bank-balances-page` agrupa por `DinzoConnection.id` (título = `connector_name`; dois iguais ficam lado a lado, com o nome da pessoa em Juntos).
- [ ] **Step 4:** `flutter test test/people/ test/money_accounts_test.dart test/budget_plan/` → PASS.
- [ ] **Step 5: Commit** `feat(pessoas): Extrato, Início, Carteiras, Bancos e Investimentos por pessoa`

### Task 7: Uma tela só para contas, bancos e pessoas

**Files:**
- Create: `lib/accounts/accounts-page.dart` (substitui `AccountsSheet` e `DailyBanksPage`)
- Modify: `lib/records/records-page.dart:608` e `lib/dinzo/dinzo-settings-page.dart` (os dois itens viram um, "Contas e bancos", que abre a mesma página)
- Delete: `lib/accounts/accounts-sheet.dart`, `lib/dinzo/daily-banks-page.dart` (o conteúdo vai para a página nova)
- Test: `test/accounts/accounts_page_test.dart`

**Interfaces:**
- Consumes: `People`, `PersonView`, `ConnectionsCache`, `reassignOwners`, `DailyBanks` (o que a `DailyBanksPage` fazia), `MoneyAccounts` (empresas, nomes e documentos, mostrar/ocultar).
- Produces: `class AccountsPage extends StatefulWidget` com `static Future<void> open(BuildContext context)`.
- Layout, de cima para baixo:
  - Título "Contas" com a Visão na mesma linha: `SegmentedButton` com uma opção por pessoa + "Juntos". Não aparece na instalação travada.
  - Uma seção por pessoa (nome editável no menu ⋮ do título; "Nova pessoa" no fim). Dentro dela, um cartão por conexão (`BankMark`, nome do banco, situação). Embaixo, as contas e os cartões da conexão (cartão com os finais), cada final com o menu "Quem usa". Conexão nova tem o selo "nova". No cartão da conexão, o menu "Dono" lista as pessoas, chama `setConnectionOwner` + `reassignOwners` e mostra um `SnackBar` "N lançamentos movidos". No mesmo cartão: o seletor Dia a dia/Investir e os produtos, como na `DailyBanksPage`.
  - Contas sem conexão, com menu "Dono".
  - Empresas, como no `AccountsSheet` (empresa pertence à pessoa principal).
  - "Esta instalação": `ListTile` com menu "Todas as pessoas" / "Só <nome>" (`People.lock`).
- Textos sem explicação longa: subtítulos de uma linha no máximo.

- [ ] **Step 1: Testes de widget que falham** em `test/accounts/accounts_page_test.dart` (conexões inventadas no `ConnectionsCache`):
  - `moving a connection to another person`: tocar "Dono" no cartão de `c2` → escolher "Ana" → `People.ownerOfAccount('a2') == ana.id` e o cartão aparece na seção da Ana.
  - `locked install hides the view switch`: `lock(ana)` → sem `SegmentedButton`.
  - `new connection badge`: conexão sem dono marcado mostra "nova"; depois de escolher o dono, não mostra.
- [ ] **Step 2:** `flutter test test/accounts/accounts_page_test.dart` → FAIL.
- [ ] **Step 3: Implementar** a página e trocar as duas entradas.
- [ ] **Step 4:** `flutter test test/accounts/ test/money_accounts_test.dart` + `flutter analyze` → PASS, sem avisos novos.
- [ ] **Step 5: Commit** `feat(pessoas): uma tela para contas, bancos e o dono de cada conexão`

### Task 8: Cartão adicional para as duas pessoas

**Files:**
- Modify: `lib/components/known-tags.dart` (tag fixa `Outra pessoa`, `KnownTagKind.origin`, ícone `Icons.people_alt_outlined`)
- Modify: `lib/dinzo/dinzo-sync-engine.dart` (`DinzoSnapshot.cardFinal`, JSON `k`; `syncedTagsFor` põe a tag; linha da nota `Compra de: <nome>`)
- Modify: `lib/models/record.dart` (marcação de tela `bool otherCardView = false`, como `isSingleSideTransferView`)
- Modify: `lib/people/person-view.dart` (`filter` inclui as compras feitas no cartão de outra pessoa)
- Create: `lib/people/other-cards.dart` (cache da instalação travada)
- Modify: `lib/records/components/records-per-day-card.dart` (`otherCardView` esmaecido, como a estimativa; nada de linha ou selo a mais)
- Modify: os totais do Extrato e do Início (`tab_records_controller.dart`, `dashboard-page.dart`) pulam `otherCardView`
- Test: `test/people/other_card_test.dart`

**Interfaces:**
- Consumes: `People.userOfCard`, `People.ownerOfAccount`, `PersonView`.
- Produces: `KnownTag` `'Outra pessoa'` (`People.otherPersonTag`), exibida como os outros ícones de origem, no espaço das tags. O card do Extrato não ganha linha nem texto.
- Produces: `DinzoSnapshot.cardFinal` (`String?`, `card_number` como vem). Snapshot antigo sem `k`: o final sai da linha `Cartão final NNNN` da nota.
- Produces: quando `userOfCard(accountId, final) != ownerOfAccount(accountId)`, `syncedTagsFor` inclui `Outra pessoa`, e `notesWithBankName` põe `Compra de: <nome de quem usa>` logo abaixo de `Cartão final …` (mesma regra das outras linhas da sincronização: substitui a própria linha, nunca mexe no resto). Ao desmarcar o final, a tag sai e a linha também.
- Produces: `PersonView.buyerOf(Record r) → String?`: quem usa o cartão, quando ≠ dono da conta; senão nulo.
- Produces: na visão de quem comprou (≠ Juntos), uma cópia com `otherCardView = true`, a tag `Outra pessoa` e a nota `No cartão de: <nome do dono>`, esmaecida e fora de qualquer soma. Em Juntos e na visão do dono, só a original.
- Produces: `class OtherCards { static Future<void> store(List<DinzoTransaction>); static Future<List<Record>> load(); }` (`dinzo_other_cards.json`). Na instalação travada, o sync guarda as transações dos cartões de outras pessoas cujo `userOfCard` é a trava. O Extrato as mostra como `otherCardView`; nunca vão para o banco.

- [ ] **Step 1: Testes que falham** em `test/people/other_card_test.dart`:
  - `owner gets the tag and the note line`: compra em `a1` (eu), final `5678` marcado para Ana → `syncedTagsFor` contém `Outra pessoa`; a nota tem `Cartão final 5678` e, logo abaixo, `Compra de: Ana`.
  - `unmarking removes both`: desmarcar o final → sem a tag e sem a linha `Compra de:`; o resto da nota fica igual.
  - `buyer sees it faded and outside the totals`: visão Ana → a cópia tem `otherCardView == true` e a tag; o total do mês da Ana não muda com ela.
  - `together shows it once`: Juntos → 1 lançamento.
  - `old snapshot reads the final from the note`: snapshot sem `k`, nota `No banco: X\nCartão final 5678` → `buyerOf == ana`.
  - `locked install keeps them out of the database`: sync travado em Ana → nenhum registro novo de `a1`; `OtherCards.load()` tem a compra.
- [ ] **Step 2:** `flutter test test/people/other_card_test.dart` → FAIL.
- [ ] **Step 3: Implementar.**
- [ ] **Step 4:** `flutter test test/people/ test/records/ test/dinzo/bank_name_notes_test.dart test/known_tags_test.dart` → PASS.
- [ ] **Step 5: Commit** `feat(pessoas): compra no cartão adicional com a tag de outra pessoa`

### Task 9: Teste no real com um banco seu fingindo ser dela

Sem código novo: é a verificação pedida.

- [ ] **Step 1: Backup.** Com o app fechado, copiar o banco e o `shared_preferences.json` de `~/.local/share/app.aupp` para `~/Documents/aupp/antes-perfis-20261215/`.
- [ ] **Step 2:** `scripts/check-data.sh` → sem erros (o esquema 38 aplicado numa cópia).
- [ ] **Step 3: Rodar debug** (desktop) e anotar: o saldo de cada carteira, o total do Extrato do mês e as faturas do Início.
- [ ] **Step 4:** Em Contas: "Nova pessoa" (nome de teste) e marcar a conexão Mercado Pago como dela. Conferir: o `SnackBar` com N movidos; na Visão dela, só os lançamentos, o saldo e a fatura do Mercado Pago; na Visão Eu, o resto; em Juntos, os números do Step 3.
- [ ] **Step 5:** "Esta instalação" só se escolhe numa instalação vazia (antes do primeiro sync; revisão final, C1): na sua, com dados, ela aparece fixa em "Todas as pessoas". A trava se testa na instalação dela, escolhida antes do primeiro sync.
- [ ] **Step 6:** Marcar o Mercado Pago de volta como seu → saldos e totais iguais aos do Step 3. Apagar a pessoa de teste.
- [ ] **Step 7:** `scripts/check-data.sh` e `scripts/dinzo-audit.sh` → sem divergência nova, `totais` batendo.
- [ ] **Step 8:** Registrar em `private/DINZO.md` (seção nova "Perfis por pessoa", 2026-12-15): a regra do dono por conexão, os ids de Ajuste, que `/v1/overview` e `/v1/me` saíram do app e o resultado da conferência.
