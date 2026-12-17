# Início mais enxuto, compras marcadas e carregando discreto: plano

> **Para quem executa:** SUB-SKILL OBRIGATÓRIA: superpowers:executing-plans (ou subagent-driven-development). Os passos usam `- [ ]`.

**Objetivo:** tirar do Início os títulos que não dizem nada, deixar a compra marcada riscada no Início até limpar, e dar a todo clique que chama o servidor um carregando discreto que impede clique duplo.

**Arquitetura:**
- O carregando é um componente só, `Ocupado.rodar`, inspirado no `LoadPopUpBetter` (modo `discreto`) de outro projeto do usuário:
  - abre uma rota transparente que engole toques e teclas;
  - mostra um iconezinho girando no canto superior direito;
  - não escurece a tela;
  - fecha quando a ação termina.
- Os cliques passam a usar esse componente área por área.
- Os pontos que vários cliques compartilham entram primeiro: `mudarNoServidor` da família e o salvar do lançamento.

**Tecnologia:** Flutter (widget tests), AUPP API real nos testes que precisam dele (`test/api/api_server.dart`).

**Pedido (do usuário, 2026-12-17):**
1. Remover do Início "O mês · dezembro" e "Orçamento · dezembro". O "Ajustar" vai para o canto direito da linha "100% = R$ 18.339,08 de receita". A aba Orçamento fica literalmente igual (hoje o Ajustar dela fica embaixo).
2. Compras: "hj marcou some, nao quero, marcou fica riscado, tanto na lista aberta, quanto na lista q aparece no inicio". A marcada só sai ao limpar.
3. Trazer o `LoadPopUpBetter` de outro projeto do usuário, no jeito do modo `discreto`. Vale para tudo que sai de um clique e chama o servidor: protege contra clique duplo e outros toques, só um iconezinho no canto, sem escurecer.
4. Testes completos só no fim. Durante o trabalho, só os testes do que mudou.

## Regras gerais

- Textos em pt-BR. Nada de nota explicativa na tela.
- Conta e dado ficam no Rust. O Flutter só mostra.
- `dart format` só nos arquivos mudados.
- Um commit por tarefa, em Conventional Commits pt-BR, com push, sem assinatura.
- Sem código velho: o que for substituído sai.

## Pontos de atenção na revisão

1. **Ação que falha.** O carregando fecha, o erro chega a quem chamou (a mensagem de sempre) e a tela volta a aceitar toque.
2. **Ação que demora mais de 15 s** (servidor fora). Aparece "Liberar" no rodapé para soltar a tela. A ação continua e o resultado ainda chega a quem chamou.
3. **Ação que abre um diálogo próprio no meio** (ex.: confirmar). O diálogo vem antes do `Ocupado`. Só a chamada ao servidor fica dentro dele, para o carregando nunca ficar por cima de uma pergunta.
4. **Tela fechada antes de a ação acabar.** Sem `setState` depois de `dispose` e sem a rota do carregando ficar órfã.
5. **"Voltar" do Android durante o carregando.** Não fecha nada enquanto a ação roda.

---

### Tarefa 1: Orçamento sem título, com o Ajustar na linha da receita (Início, aba e Extrato no computador)

**Arquivos:**
- Modificar: `lib/budget_plan/budget-plan-groups.dart`. Novo parâmetro `acao` no canto direito da linha "100% = …".
- Modificar: `lib/dashboard/dashboard-page.dart`:
  - `_section(String? title, …)`: sem título, sem a linha de título;
  - "O mês" sem título;
  - "Orçamento" sem título, com o Ajustar dentro do `BudgetPlanGroups`.
- Modificar: `lib/budget_plan/budget-plan-tab.dart`:
  - `BudgetPlanTab`: sai o Ajustar de baixo e vai para `acao`;
  - `BudgetPlanSummaryCard`: sai a linha "Orçamento · título" e o Ajustar vai para `acao`.
- Teste: `test/budget_plan/budget_plan_groups_test.dart` (novo).

**Interfaces:**
- Produz: `BudgetPlanGroups({…, Widget? acao})`. Sem `acao`, a linha fica como hoje.

- [ ] **Passo 1: Teste que falha.** `o Ajustar fica na linha da receita`:
  - monta `BudgetPlanGroups` com um `BudgetPlanSnapshot` inventado (receita 1000, um grupo em 100%) e `acao: TextButton(onPressed: …, child: Text('Ajustar'))`;
  - espera `find.text('Ajustar')` uma vez;
  - espera `(t.getCenter(find.text('Ajustar')).dy - t.getCenter(find.textContaining('100% =')).dy).abs() < 12`;
  - o toque em Ajustar chama o callback.
- [ ] **Passo 2:** `timeout 300 flutter test test/budget_plan/budget_plan_groups_test.dart`. Esperado: FALHA (parâmetro `acao` não existe).
- [ ] **Passo 3: Implementar.** A linha da receita vira `Row(Expanded(texto), acao)`. Os três usos passam a usar `acao` e perdem o título.
- [ ] **Passo 4:** o mesmo teste. Esperado: PASSA. `dart analyze lib/budget_plan lib/dashboard` sem erro.
- [ ] **Passo 5: Commit** `feat(orçamento): sem títulos; Ajustar na linha da receita no Início, na aba e no Extrato`.

### Tarefa 2: compra marcada fica riscada no Início até limpar

Hoje o servidor manda ao Início só as abertas (`compras::abertos`), e o card marca sempre `true`.

**Arquivos:**
- Modificar: `server/api/src/familia/compras.rs`. `abertos` vira `do_inicio(con, n) -> (Vec<Item>, usize)`: os itens do Mercado, as abertas primeiro e as marcadas depois, os `n` primeiros, e quantos ficaram de fora.
- Modificar: `server/api/src/familia/mod.rs`. `inicio` devolve `"compras": {"itens": […], "mais": N}`.
- Modificar: `lib/familia/familia-api.dart` (`InicioFamilia.mais` no lugar de `abertas`) e `lib/familia/compras-card.dart`:
  - "e mais N" vem de `mais`;
  - tocar a caixa manda o valor tocado (desmarcar também).
- Testes: `familia::compras` (Rust); `test/familia/compras_test.dart` e `familia_api_test.dart`.

- [ ] **Passo 1: Testes que falham.**
  - Rust, `inicio_mostra_as_marcadas_riscadas_depois_das_abertas`:
    - itens a, b, c, com b marcada;
    - `do_inicio(con, 5)` dá nomes `[a, c, b]` (b com `comprado`) e 0 de fora;
    - com `n = 2`, dá `[a, c]` e 1 de fora.
  - Flutter, `marcada no Início fica riscada até desmarcar`:
    - card alimentado por `FamiliaApi.inicio()`, recarregando no `onChanged`;
    - tocar a caixa de "Leite" deixa "Leite" no card com a caixa marcada;
    - tocar de novo desmarca.
- [ ] **Passo 2:** `cargo test -q compras` e `timeout 300 flutter test test/familia`. Esperado: FALHA.
- [ ] **Passo 3: Implementar** como nos arquivos acima. `docs/AUPP-API.md` (família) diz que o Início traz as marcadas riscadas até limpar.
- [ ] **Passo 4:** os mesmos testes. Esperado: PASSA.
- [ ] **Passo 5: Commit** `feat(compras): a marcada fica riscada no Início até limpar`. Precisa `scripts/api-install.sh` no deploy.

### Tarefa 3: `Ocupado.rodar`, o carregando discreto

**Arquivos:**
- Criar: `lib/components/ocupado.dart`.
- Teste: `test/components/ocupado_test.dart` (novo).

**Interfaces:**
- Produz:
  - `class Ocupado` com `static Future<T?> rodar<T>(BuildContext context, Future<T> Function() acao)`;
  - `static bool get rodando`.
- Comportamento:
  - Enquanto uma ação roda, outra chamada a `rodar` não executa a sua e devolve `null` (o clique duplo).
  - O erro da ação sobe para quem chamou.

Como no `LoadPopUpBetter` discreto:
- `DialogRoute` no navegador raiz, com `barrierColor: Colors.transparent`, `barrierDismissible: false` e sem animação;
- `PopScope(canPop: false)` e um `Focus` que engole teclas;
- um `AbsorbPointer` na tela toda;
- no canto superior direito (`SafeArea`, margem 12), uma caixa de 36×36 com `CircularProgressIndicator(strokeWidth: 2.2)` de 18×18 na cor `primary`, fundo `surface` a 72%;
- a ação começa depois do primeiro quadro da rota (`endOfFrame`);
- depois de 15 s, um `TextButton('Liberar')` no rodapé tira a rota, e a ação segue.

- [ ] **Passo 1: Testes que falham**, cada um com um `Completer` como ação:
  - `trava a tela e mostra o iconezinho`: durante a ação, `find.byType(CircularProgressIndicator)` um e o toque num botão de baixo não conta; depois de completar, a rota sai e o toque volta a contar.
  - `clique duplo roda uma vez`: duas chamadas seguidas e só uma ação executa; a segunda devolve `null`.
  - `não escurece`: o `ModalBarrier` da rota tem cor transparente.
  - `erro fecha e sobe`: a ação lança `StateError`; `rodar` lança o mesmo erro e a rota saiu.
  - `voltar não fecha`: `t.binding.handlePopRoute()` durante a ação deixa a rota no lugar.
  - `depois de 15 s dá para liberar`: `t.pump(const Duration(seconds: 15))` mostra "Liberar"; tocar tira a rota, e completar a ação depois ainda devolve o valor.
- [ ] **Passo 2:** `timeout 300 flutter test test/components/ocupado_test.dart`. Esperado: FALHA (arquivo não existe).
- [ ] **Passo 3: Implementar** `lib/components/ocupado.dart` com a interface acima.
- [ ] **Passo 4:** o mesmo teste. Esperado: PASSA.
- [ ] **Passo 5: Commit** `feat(app): carregando discreto que trava o clique enquanto o servidor responde`.

### Tarefa 4: os cliques da família e do lançamento

**Arquivos:**
- `lib/familia/familia-secao.dart`: `mudarNoServidor` passa a rodar `mudar` dentro de `Ocupado.rodar`. Com isso, compras, humor e lembretes, que já usam esse caminho, ficam cobertos.
- `lib/records/edit-record-page.dart`: o salvar e o apagar (o ícone do app bar e o botão de salvar), incluindo o envio do nome e da categoria à Dinzo.
- `lib/records/components/records-per-day-card.dart`, `lib/records/iof-link-ui.dart`, `lib/records/refund-link.dart` (UI), `lib/dinzo/estimate-link.dart` (UI): vincular e desvincular.
- Teste: `test/familia/compras_test.dart` e `test/familia/humor_card_test.dart` (os de hoje, que tocam e esperam o servidor).

- [ ] **Passo 1: Teste que falha.** Em `humor_card_test.dart`, `tocar numa carinha trava a tela até o servidor responder`:
  - toca '🥰';
  - um `t.pump()` sem esperar o servidor;
  - espera `find.byType(CircularProgressIndicator)` um e `Ocupado.rodando` verdadeiro;
  - depois de o servidor responder (laço `runAsync` + `pump` de hoje), nenhum `CircularProgressIndicator`.
- [ ] **Passo 2:** `timeout 300 flutter test test/familia/humor_card_test.dart`. Esperado: FALHA (não há carregando).
- [ ] **Passo 3: Implementar** com `Ocupado.rodar` nos pontos listados. Diálogos de confirmação ficam antes, fora do `rodar`.
- [ ] **Passo 4:** `timeout 300 flutter test test/familia test/records test/iof_link_test.dart test/estimate_match_test.dart`. Esperado: PASSA.
- [ ] **Passo 5: Commit** `feat(app): carregando discreto na família e nos lançamentos`.

### Tarefa 5: os outros cliques que chamam o servidor

**Inventário** (de onde sai a lista; repetir antes de começar):
- `grep -rnE "(onPressed|onTap|onLongPress|onChanged|onSubmitted|onSelected|onConfirm)\s*:\s*\(?[^)]*\)?\s*async" lib`, que hoje dá 70 em 23 arquivos;
- os handlers nomeados (`onPressed: _save` etc.) cujo corpo chama `ServiceConfig.database`, `SpacePrefs.set*`, `PortablePrefs.set*`, `FamiliaApi`, `ApiClient.call`, `ApiTrabalhos`, `DinzoSyncService.push*` ou `refresh*` dos caches.

Áreas, um commit cada:
1. `lib/wallets`, `lib/categories`, `lib/tags`, `lib/recurrent_record_patterns`.
2. `lib/budget_plan` (o Salvar), `lib/investments`, `lib/accounts`, `lib/dashboard` (botões de atualizar).
3. `lib/fiscal` (`fiscal-setup-page.dart`, `fiscal-page.dart`, `fiscal-tools.dart`).
4. `lib/settings`, `lib/dinzo` (ajustes), `lib/people`.

Ficam de fora, de propósito:
- leituras que só enchem a tela ao abrir, sem clique;
- o puxar para atualizar dos Lançamentos, que tem a pílula própria;
- trabalhos em segundo plano.

- [ ] **Passo 1:** para cada área, aplicar `Ocupado.rodar` em volta da chamada ao servidor de cada clique do inventário.
- [ ] **Passo 2:** `dart analyze lib` sem erro; rodar os testes da pasta da área (`test/<área>` quando existir).
- [ ] **Passo 3: Commit** por área, `feat(app): carregando discreto em <área>`.

### Tarefa 6: fim

- [ ] Suíte completa: `cd server/api && cargo test -q` e `timeout 1500 flutter test`.
  - Os dois testes de `test/settings/web_settings_test.dart` já falhavam antes deste plano (procuram "Servidor e integrações" nos Ajustes, item que saiu em `d93dbc15`). Ou se acerta o teste, ou ficam registrados como falha antiga.
- [ ] Backup não é preciso (nada muda no banco).
- [ ] Deploy: web (`server/sync/deploy.sh`), Linux (`scripts/deploy-linux.sh`), APK (`scripts/build-apk.sh` + `adb install` pelo Tailscale). Servidor (`scripts/api-install.sh`) por causa da tarefa 2.
