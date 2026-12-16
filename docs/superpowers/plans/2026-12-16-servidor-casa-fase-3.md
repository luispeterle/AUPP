# Servidor de casa, fase 3: os trabalhos no servidor — Plano de implementação

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** tudo o que grava dado sozinho roda no servidor de casa, em Rust: a sincronização da Dinzo (rápida a cada 3 h, completa todo dia 1º com pendências), a carteira 1×/dia, as recorrentes, o ajuste do dinheiro do dia, os backups cifrados no R2 e o relay das APIs. Os aparelhos não chamam a Dinzo nem geram nada.

**Architecture:** um módulo por assunto em `server/casa/src/`, portado do Dart **como está** (mesmas regras, mesmas expressões regulares, mesmos textos), com os testes do Dart traduzidos para Rust como gabarito. A lógica grava pelo mesmo código dos métodos da fase 1 (`metodos::lancamentos::gravar` etc.), dentro de `historico::registrando` com `sem_automatico` (o que a máquina faz sozinha não entra no Histórico, como hoje com `AutomaticWrites`). Um agendador (`trabalhos.rs`) dispara cada trabalho e manda o andamento aos aparelhos (`{"ev": "trabalho", ...}`).

**Tech Stack:** a da fase 1, mais `reqwest` (rustls), `regex`, `aes-gcm`, `chrono-tz` (fuso de cada lançamento) e `tokio` com relógio.

**Spec:** `docs/superpowers/specs/2026-12-16-servidor-casa-design.md`

## Global Constraints

- As das fases 1 e 2.
- Porte fiel: cada função Rust diz no comentário de qual função Dart veio (`// dinzo-sync-engine.dart: skipReason`), e o teste Rust tem o mesmo nome do teste Dart (em snake_case) com os mesmos dados e as mesmas expectativas. Teste do Dart que não se aplica (tela, preferência do aparelho) é listado no ledger com o motivo.
- Segredos do servidor em `~/Drive/AUPP/segredos/` (`AUPP_SEGREDOS` troca): `dinzo.txt` (chave da Dinzo), `brapi.txt`, `sec.txt` (contato da SEC), `r2.txt` (token de aparelho do Worker para enviar os backups), `chaves/<espaço>.txt` (chave de cada espaço para cifrar o backup, a mesma de `private/sync_key_<espaço>.txt`). Nunca no git nem no log.
- A Dinzo permite 5.000 pedidos por dia: o servidor conta os seus (como `dinzo-rate-limit.dart`) e nunca passa de 4.000 sozinho.
- Os testes nunca chamam a Dinzo de verdade (servidor HTTP falso no teste).
- Tabelas novas do servidor (estado dos trabalhos, pendências, cópias da Dinzo) ficam em `casa.db` ou numa migração `0040` dos bancos de espaço quando forem dados da pessoa; migração do esquema sobe `PRAGMA user_version` e o app só a lê depois da fase 4.

## Review Focus

- **Duas sincronizações ao mesmo tempo** (a das 3 h e uma pedida à mão): a segunda espera ou é recusada, nunca grava em dobro. Teste na Task 7.
- **A Dinzo fora do ar ou no limite no meio de uma sincronização:** nada fica pela metade (a aplicação é uma transação), e a próxima tenta de novo. Teste na Task 3.
- **Uma pendência resolvida em dois aparelhos ao mesmo tempo:** vale a primeira; a segunda recebe "já resolvida". Teste na Task 8.
- **O PC volta depois de dias desligado:** cada trabalho atrasado roda uma vez (não uma por período perdido); o dia 1º perdido roda a completa assim que volta. Teste na Task 7.
- **Lançamento perto da meia-noite num fuso diferente:** o dia é o do fuso do lançamento, como no app. Teste na Task 6.

---

### Task 1: Cliente da Dinzo

- Ler: `lib/dinzo/dinzo-api.dart`, `lib/dinzo/dinzo-models.dart`, `lib/dinzo/dinzo-rate-limit.dart`, `lib/dinzo/dinzo-taxes.dart` (os modelos).
- Criar: `server/casa/src/dinzo/{mod.rs,api.rs,modelos.rs,limite.rs}`, `server/casa/src/segredos.rs`.
- Interface: `pub struct Dinzo { .. }` com `Dinzo::nova(chave: String, base: String)` e os mesmos métodos de `DinzoApi` (`accounts`, `categories`, `transactions(de, ate)`, `investment_ids`, `investment(id)`, `connections`, `accounts_raw`, `card_bills`, `subscriptions`, `investment_income`, `overview`, `rename_transaction`, `set_transaction_category`, `refresh_connections`, `investment_connectors`); erros como `DinzoApiException` (`status`, `code`, `message`) e `DinzoOffline`.
- Testes: os de `test/dinzo/dinzo_rate_limit_test.dart` e `test/dinzo/dinzo_taxes_test.dart`; um servidor axum falso responde as rotas com JSON inventado e os modelos leem igual ao Dart.
- Commit `feat(casa): cliente da Dinzo no servidor`.

### Task 2: O motor da sincronização

- Ler: `lib/dinzo/dinzo-sync-engine.dart` inteiro, `lib/dinzo/estimate-link.dart`, `lib/people/person-sync.dart`, `lib/dinzo/dinzo-default-categories.dart`.
- Criar: `server/casa/src/dinzo/motor.rs` (`DinzoSnapshot`, `DinzoLink`, `PlanKind`, `SkipReason`, `PlanItem`, `SyncPlan`, `Motor` com as funções que o Dart recebe por parâmetro como campos de uma `struct Regras`).
- Testes: `dinzo_sync_engine_test.dart` (52), `broker_transfer_test.dart` (29), `money_on_the_way_test.dart` (10), `single_side_transfer_totals_test.dart` (5), `batch_identical_records_test.dart` (6), `bank_name_notes_test.dart` (1), `estimate_patterns_test.dart` (5).
- Commit `feat(casa): motor da sincronização da Dinzo no servidor`.

### Task 3: Aplicar a sincronização

- Ler: `lib/dinzo/dinzo-sync-service.dart` (a parte sem tela: buscar, planejar, aplicar, empurrar título e categoria), `lib/dinzo/split-payment.dart`, `lib/dinzo/broker-orders.dart`, `lib/people/other-cards.dart`, `lib/services/database/dinzo-duplicates.dart`, `lib/dinzo/dinzo-sync-log.dart`.
- Criar: `server/casa/src/dinzo/aplicar.rs`, `.../divisao.rs`, `.../ordens.rs`, `.../registro.rs` (o log da sincronização vai para `casa.db`).
- Interface: `pub fn sincronizar(estado: &Estado, espaco: &str, modo: Modo) -> Result<Resultado, Erro>` (`Modo::Rapida` = os dias de sempre, `Modo::Completa` = tudo o que a Dinzo tiver; `Resultado` com aplicados, pendências e o resumo do log). Busca fora do banco, aplica tudo numa transação (`registrando` com `sem_automatico`).
- Testes: `split_payment_test.dart` (4), `broker_orders_test.dart` (4), `auto_sync_review_test.dart` (7), e `dinzo_fora_no_meio_nao_deixa_nada_pela_metade`.
- Commit `feat(casa): o servidor aplica a sincronização da Dinzo`.

### Task 4: Dinheiro do dia

- Ler: `lib/dinzo/daily-money.dart`, `lib/accounts/money-accounts.dart` (empresas), `lib/people/people.dart` (pessoas: lidas de `space_prefs`).
- Criar: `server/casa/src/dinheiro.rs` (`balances`, `reconcile`, `refresh_from_cache` como no Dart).
- Testes: os de dinheiro do dia em `test/` (`grep -l DailyMoney test`) que não dependem de tela.
- Commit `feat(casa): ajuste do dinheiro do dia no servidor`.

### Task 5: Carteira, painel e conexões da Dinzo no banco

- Ler: `lib/investments/investments-cache.dart`, `lib/dashboard/dashboard-data.dart` (`DashboardCache.refresh`), `ConnectionsCache` em `lib/people/people.dart`.
- Criar: tabela `dinzo_copias(nome TEXT PRIMARY KEY, json TEXT, em INTEGER)` em cada banco de espaço (migração `0040`, `user_version` 40); `server/casa/src/dinzo/copias.rs` (`carteira`, `painel`, `conexoes`: buscar e gravar) e os pedidos `dinzo.copia {nome}`.
- No app (modo servidor): `InvestmentsCache.load`, `DashboardCache.load`, `ConnectionsCache.load` leem por `dinzo.copia`; `refresh` vira um pedido de trabalho (Task 7). O app de hoje (sem servidor) não muda.
- Testes: `carteira_e_salva_e_lida_igual` (o JSON que o app lê é o que `InvestmentsSnapshot.toJson` gera), e no app `test/casa/casa_dinzo_copias_test.dart`.
- Commit `feat(casa): carteira e painel da Dinzo no banco de casa`.

### Task 6: Recorrentes

- Ler: `lib/services/recurrent-record-service.dart`, `lib/models/recurrent-period.dart`.
- Criar: `server/casa/src/recorrentes_gerar.rs` (`gerar(espaco, agora)`: os lançamentos que já venceram; os futuros continuam sendo só mostrados pelo app).
- Testes: `test/recurrent_record_test.dart` (os que geram) e `meia_noite_no_fuso_do_lancamento`.
- Commit `feat(casa): o servidor gera as recorrentes`.

### Task 7: Agendador e pedidos de trabalho

- Criar: `server/casa/src/trabalhos.rs`: tabela `trabalhos(nome TEXT PRIMARY KEY, ultimo INTEGER, mes TEXT)` em `casa.db`; a cada minuto vê o que venceu: Dinzo rápida a cada 3 h, Dinzo completa no 1º dia do mês (ou na primeira hora em que o PC estiver ligado depois dele), carteira às 6 h, recorrentes às 0 h 05, dinheiro do dia depois de cada Dinzo. Um trabalho por vez por espaço; atrasado roda uma vez.
- Pedidos: `trabalho.dinzo {modo: "rapida"|"completa"}`, `trabalho.carteira`, `trabalho.estado` (o último de cada um, para a tela); andamento empurrado como `{"ev": "trabalho", "s", "nome", "estado", "texto"}`.
- Testes: `duas_sincronizacoes_ao_mesmo_tempo_nao_gravam_em_dobro`, `pc_volta_depois_de_dias_roda_cada_um_uma_vez`, `dia_primeiro_perdido_roda_a_completa`.
- Commit `feat(casa): agendador dos trabalhos do servidor`.

### Task 8: Pendências

- Criar: tabela `pendencias(id INTEGER PRIMARY KEY, espaco, criada, tipo, dados TEXT, resolvida INTEGER, escolha TEXT)` em `casa.db`; o que o plano da Dinzo marca para revisão (`needsReview`) vira pendência em vez de ser aplicado; pedidos `pendencias.listar`, `pendencias.resolver {id, escolha}` (aplica a escolha).
- Testes: `revisao_vira_pendencia`, `resolver_aplica_a_escolha`, `resolver_duas_vezes_da_ja_resolvida`.
- Commit `feat(casa): pendências da Dinzo no servidor`.

### Task 9: Backup cifrado no R2

- Ler: `lib/hybrid_sync/hybrid-sync-core.dart` (`SealedSnapshot`: o formato que os backups de hoje usam), `DailyBackup` em `lib/hybrid_sync/hybrid-sync.dart`.
- Criar: `server/casa/src/backup.rs`: uma vez por dia por espaço, o arquivo do banco (`VACUUM INTO`), selado no mesmo formato (AES-256-GCM com a chave do espaço), enviado ao Worker (`PUT /v1/s/<espaço>/files/aupp_backup_<data>_casa.enc`) com o token de `r2.txt`; guarda os últimos 30.
- Testes: `backup_abre_com_o_codigo_do_app` (um teste Dart abre o arquivo selado pelo Rust com `SealedSnapshot.parse` e a chave), `um_por_dia`.
- Commit `feat(casa): backup diário cifrado do servidor no R2`.

### Task 10: Relay das APIs pelo IP de casa

- Ler: `relay` em `server/sync/src/lib.rs`, `lib/services/relay-client.dart`.
- Criar: `server/casa/src/relay.rs` (`/v1/ext/<host>/...`, os mesmos hosts, a chave da brapi e o contato da SEC dos segredos); no app, com o servidor ligado, o `RelayClient` usa o servidor de casa como base.
- Testes: `relay_so_hosts_conhecidos`, `relay_poe_a_chave_da_brapi` (servidor falso no lugar da brapi).
- Commit `feat(casa): relay das APIs pelo servidor de casa`.

## Fim da fase

- [ ] `cargo test` inteiro; os testes do Dart que mudaram.
- [ ] Plano da fase 4.
