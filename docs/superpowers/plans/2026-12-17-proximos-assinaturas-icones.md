# Próximos, assinaturas, ícones e avisos — plano

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** a assinatura da Laís sai do Início do Luis; o Início para de gastar a Dinzo; todo atualizar que gasta a Dinzo pergunta antes; "Próximos" com a regra do mês/7 dias para assinaturas e estimativas, sem a linha de impostos; renomear assinatura; ícones de marca nos Próximos e nas telas de vínculo (Cloudflare novo); a frase do humor ao lado da Laís; o aviso da Nikos que diz o que houve; o emoji do sorriso leve.

**Architecture:** o filtro do painel por pessoa e o nome das assinaturas ficam no AUPP API (Rust), na cópia `dinzo:painel` de cada espaço. O resto é tela no Flutter, que só mostra. O servidor já busca a Dinzo sozinho (rápida a cada 3 h, completa 1x por mês, carteira e painel todo dia às 6 h): o app não busca por conta própria.

**Tech Stack:** Rust (axum, rusqlite), Flutter/Dart.

**Spec:** os pedidos do usuário em 2026-12-17 (conversa); decisões dele: Investimentos Rápido = carteira, Completo = sincronização completa.

## Global Constraints

- Conta no Rust, Flutter só mostra. Nomes aupp-api/api. Só master; commit e push sem co-autor, em pt-BR Conventional Commits.
- Testes só do que mudou durante o trabalho; suítes completas só na última tarefa.
- Nada de cota da Dinzo em teste (servidor falso de `AUPP_DINZO_URL`).
- UI sem textos explicativos longos.
- `dart format` só nos arquivos mudados que já estavam formatados.
- `private/extensions` é ignorado pelo git: muda e testa lá, sem commit.

## Review Focus

1. Assinatura e estimativa da mesma coisa (Anthropic na Dinzo, "Claude" na estimativa): uma linha só nos Próximos, a da estimativa.
2. Assinatura de cobrança anual ou sem dia (`charge_day` nulo): fica fora dos Próximos (não há data na janela).
3. Renomear com nome vazio volta ao nome da Dinzo; a próxima busca da Dinzo (6 h) mantém o nome dado.
4. Frase dela longa ou duas outras pessoas: a minha frase vai para baixo das minhas carinhas, nunca corta a dela.
5. Pessoa vendo o espaço da outra (só ver): renomear assinatura é recusado.

---

### Task 1: o painel de cada espaço só com as contas da pessoa dele

Hoje `trabalhos::carteira` filtra o painel com `DoEspaco::aqui_ve`, que aceita a conta de **qualquer** espaço do servidor. Por isso a Claro (conta da Laís) aparece no espaço `eu`.

**Files:**
- Modify: `server/api/src/trabalhos.rs` (o `ve` usado em `copias::painel`, perto da linha 361).
- Test: `server/api/src/trabalhos.rs` (módulo de testes, junto de `cada_espaco_sincroniza_com_as_proprias_escolhas_e_as_pessoas_do_global`).

- [ ] **Step 1: teste** `painel_de_cada_espaco_so_tem_as_contas_da_pessoa`: Dinzo falsa com duas contas de cartão e duas assinaturas, uma conta em conexão de `eu` e outra em conexão de `p-x` (pessoas no global). Depois do trabalho de carteira nos dois espaços: `dinzo:painel` de `eu` tem só a assinatura e as faturas da conta dele; o de `p-x`, só as dela.
- [ ] **Step 2:** `cargo test -q painel_de_cada_espaco` → FALHA (os dois têm as duas).
- [ ] **Step 3:** o `ve` do painel passa a usar `DoEspaco::inclui` (dona da conta == o espaço). Se `aqui_ve` ficar sem uso, sai.
- [ ] **Step 4:** `cargo test -q` → PASSA.
- [ ] **Step 5: commit** `fix(api): o painel de cada espaço só com as contas e assinaturas da pessoa dele`.

### Task 2: o Início não busca a Dinzo

**Files:**
- Modify: `lib/dashboard/dashboard-page.dart`: sai o `RefreshIndicator`, `_refresh`, `_refreshing` e a busca ao abrir; o Início lê `DashboardCache.load()` (a cópia do servidor) a cada carga. No app bar, a hora da cópia (`_data.fetchedAt`), como hoje.
- Modify: `lib/dashboard/dashboard-data.dart`: `DashboardCache.fetchedToday` sai se ficar sem uso.

- [ ] **Step 1:** `grep -n "RefreshIndicator\|DashboardCache.refresh\|fetchedToday" lib/dashboard` → nada no Início.
- [ ] **Step 2:** `dart analyze lib/dashboard` sem erro; `flutter test test/dashboard`.
- [ ] **Step 3: commit** `feat(início): sem puxar para atualizar e sem buscar a Dinzo sozinho; mostra a cópia do servidor`.

### Task 3: todo atualizar que gasta a Dinzo pergunta "Rápido / Completo"

**Files:**
- Create: `lib/dinzo/pergunta-sincronizar.dart`: `Future<bool?> perguntarSincronizar(BuildContext context)`, a folha de hoje do Extrato (`Rápido` → false, `Completo` → true, fora → null).
- Modify: `lib/records/records-page.dart` (`_pullToSync` usa a função).
- Modify: `lib/investments/investments-page.dart`: puxar (`PortfolioTab.onRefresh`) e "Atualizar agora" perguntam; Rápido → `_refresh()` (carteira, como hoje); Completo → `ApiTrabalhos.runDinzo(Spaces.active, full: true)` e o aviso "O servidor está sincronizando tudo"; null → nada.
- Modify: `lib/accounts/accounts-page.dart`: o botão de atualizar pergunta; Rápido → o `_refresh` de hoje; Completo → `runDinzo(full: true)`.
- Test: `test/dinzo/pergunta_sincronizar_test.dart` (já escrito: rápido → false, completo → true, fora da folha → null).

- [ ] **Step 1:** `timeout 200 flutter test test/dinzo/pergunta_sincronizar_test.dart` → FALHA (arquivo não existe).
- [ ] **Step 2:** criar a função e usar nos três lugares.
- [ ] **Step 3:** o mesmo teste e `flutter test test/records test/accounts` → PASSA.
- [ ] **Step 4: commit** `feat(dinzo): todo atualizar que gasta a Dinzo pergunta rápido ou completo`.

### Task 4: Próximos com a regra do mês/7 dias, estimativas e sem impostos

**Files:**
- Modify: `lib/dashboard/dashboard-page.dart`:
  - assinaturas só quando `_inBillsWindow(sub.nextCharge(hoje))`;
  - estimativas: as de `upcoming` com `DinzoSyncService.estimateTag`, valor negativo, `estimateMatch == null`, não pagas, dentro de `_inBillsWindow` e que não sejam já um `_duePayments`; uma linha como a de boleto (título, "estimativa · dia", valor);
  - assinatura com a mesma marca (`MerchantBrands`) ou o mesmo nome de uma estimativa da lista não aparece;
  - sai a linha de impostos: `_taxes`, `_buildTax` e a leitura do `FiscalStore` no `_loadLocal`.
- Create: `lib/dashboard/proximos.dart`: a escolha pura, para testar: `List<ActiveSubscription> assinaturasNaJanela(List<ActiveSubscription> subs, List<Record> estimativas, DateTime hoje)` e `List<Record> estimativasNaJanela(List<Record> upcoming, DateTime hoje)`. `_inBillsWindow` passa para lá (`bool naJanela(DateTime dia, DateTime hoje)`).
- Test: `test/dashboard/proximos_test.dart`.

- [ ] **Step 1: testes**, com hoje = 2026-12-17:
  - `assinatura de 23/12 entra e de 16/01 fica fora`; com hoje = 2026-12-29, a de 03/01 entra (dentro dos 7 dias);
  - `assinatura sem dia fica fora`;
  - `estimativa do mês entra; vinculada, paga ou positiva não`;
  - `Anthropic na Dinzo e estimativa Claude: só a estimativa`.
- [ ] **Step 2:** `timeout 200 flutter test test/dashboard/proximos_test.dart` → FALHA.
- [ ] **Step 3:** implementar e ligar no Início.
- [ ] **Step 4:** o teste e `flutter test test/dashboard` → PASSA.
- [ ] **Step 5: commit** `feat(início): próximos com assinaturas e estimativas do mês ou 7 dias, sem a linha de impostos`.

### Task 5: renomear assinatura

O nome fica no AUPP API (não na Dinzo): a Dinzo detecta as assinaturas de novo e o nome dado não pode depender disso.

**Files:**
- Modify: `server/api/src/dinzo/copias.rs`: `pub const NOMES: &str = "dinzo:assinaturas:nomes"` (objeto `{id: nome}`); `pub fn com_nomes(con, painel: &mut Value)` troca `merchant_name` pelo nome dado e guarda o da Dinzo em `merchant_name_dinzo`.
- Modify: `server/api/src/trabalhos.rs`: o painel passa por `com_nomes` antes de `guardar`.
- Create: `server/api/src/dinzo/assinaturas.rs`: método `dinzo.assinatura {id, nome}`: grava em `NOMES` (nome vazio apaga) e reescreve o `dinzo:painel` guardado na hora. Entra no roteamento como os outros `dinzo.*` (recusado no espaço de outra pessoa).
- Modify: `docs/AUPP-API.md` (seção Dinzo).
- Modify: `lib/dashboard/dashboard-data.dart`: `ActiveSubscription.id` (de `s['id']`).
- Modify: `lib/dashboard/dashboard-page.dart`: tocar na assinatura abre "Nome" (campo com o nome atual, "Salvar"); salva com `Ocupado.rodar` e recarrega a cópia.
- Test: Rust `assinatura_renomeada_fica_com_o_nome_dado` (grava, painel guardado com o nome novo e `merchant_name_dinzo`; nome vazio volta; `com_nomes` num painel novo mantém o nome) e no ws `renomear_assinatura_no_espaco_de_outra_pessoa_e_negado`.

- [ ] **Step 1:** os testes Rust → FALHA.
- [ ] **Step 2:** implementar; `cargo test -q` → PASSA.
- [ ] **Step 3:** a tela; `dart analyze lib/dashboard`.
- [ ] **Step 4: commit** `feat(assinaturas): renomear no AUPP; o nome fica mesmo depois da próxima busca da Dinzo`.

### Task 6: ícones de marca nos Próximos e nas telas de vínculo; Cloudflare

**Files:**
- Create: `assets/images/brands/cloudflare.png` (quadrado, do ícone oficial do site da Cloudflare).
- Modify: `lib/records/merchant-brands.dart`: `MerchantBrand('cloudflare', …, RegExp(r'CLOUDFLARE'))`; Receita também para `\bDAS\b|DARF|DCTFWEB`; `static MerchantBrand? ofText(String text)`.
- Create: `lib/records/components/record-icon.dart`: `class RecordIcon extends StatelessWidget { const RecordIcon(this.record, {this.size = 36}); }`: logo da marca, senão do investimento, senão a categoria (a mesma ordem do Extrato).
- Modify: `lib/records/iof-link-ui.dart`, `lib/records/refund-link-ui.dart` (`_icon` → `RecordIcon`), `lib/dinzo/estimate-link.dart` (o diálogo mostra `RecordIcon` da estimativa e do lançamento).
- Modify: `lib/dashboard/dashboard-page.dart`: boleto, estimativa e assinatura (pela `ofText` do nome) com o logo quando houver.
- Test: `test/merchant_brands_test.dart` (ou o que existir): `CLOUDFLARE` → cloudflare; `DAS` → receita; `ofText('Anthropic')` → claude.

- [ ] **Step 1:** testes → FALHA.
- [ ] **Step 2:** implementar; testes e `flutter test test/records` → PASSA.
- [ ] **Step 3: commit** `feat(ícones): logo da marca nos próximos e nas telas de vínculo; Cloudflare`.

### Task 7: a minha frase do humor na linha da Laís

**Files:**
- Modify: `lib/familia/humor-card.dart`: sai o "ao lado das carinhas". A linha da outra pessoa vira `Row`: emoji, nome e frase dela, e à direita a minha frase (alinhada à direita, até 2 linhas). Cabe quando a largura que sobra depois do texto dela (medido com `TextPainter`) é ≥ 120; senão, e sem outra pessoa, a minha frase fica embaixo das minhas carinhas.
- Test: `test/familia/humor_card_test.dart`: troca os dois testes de lugar da frase por:
  - `minha frase na linha da outra pessoa, à direita, quando cabe` (mesma altura da linha dela; borda direita perto da do cartão);
  - `frase dela longa: a minha fica embaixo das carinhas`;
  - `sem outra pessoa: embaixo das carinhas`.

- [ ] **Step 1:** testes → FALHA.
- [ ] **Step 2:** implementar; `flutter test test/familia` → PASSA.
- [ ] **Step 3: commit** `feat(humor): a minha frase ao lado da outra pessoa quando cabe`.

### Task 8: o aviso da Nikos diz o que houve

Hoje a pílula de uma extensão abre o histórico **da Dinzo** e limpa o aviso: não mostra nada da Nikos.

**Files:**
- Modify: `lib/records/records-page.dart`: tocar na pílula de uma extensão: com `status.prepared` abre a revisão daquele plano; senão um diálogo com `status.message` e `status.details`. O aviso só some com "OK" ou depois da revisão.
- Investigar (superpowers:systematic-debugging) por que a Nikos fica em `needsReview`/`failed` a cada abertura, em `private/extensions/lib/nikos-sync.dart`, e corrigir lá com teste em `private/extensions/test` (sem commit: pasta fora do git).

- [ ] **Step 1:** `flutter test` do teste da pílula (novo, em `test/records`): extensão falsa em `failed` com mensagem "x" → tocar mostra "x" e não abre o histórico da Dinzo → FALHA.
- [ ] **Step 2:** implementar; PASSA.
- [ ] **Step 3:** a causa da Nikos; teste lá; correção.
- [ ] **Step 4: commit** `fix(extrato): o aviso de uma extensão mostra o que houve nela`.

### Task 9: o emoji do sorriso leve

Emoji escolhido: 🙂 (U+1F642). Troca só o emoji do humor 7 em `server/api/src/familia/humor.rs` (o número fica) e o teste `os_humores_com_emoji_e_nome_e_o_novo_no_meio_sem_mudar_os_numeros`.

- [ ] **Step 1:** teste com o emoji novo → FALHA; trocar → PASSA.
- [ ] **Step 2: commit** `fix(humor): sorriso leve com 🙂`.

### Task 10: fim

- [ ] `cargo test -q` e `timeout 1500 flutter test`.
- [ ] Deploy: `scripts/api-install.sh`; refazer a carteira de `eu` e `p-de9c87fc` uma vez (poucos pedidos à Dinzo) para a Claro sair hoje; web (`server/sync/deploy.sh`), Linux (`scripts/deploy-linux.sh`), APK (`scripts/build-apk.sh` + adb pelo Tailscale).
