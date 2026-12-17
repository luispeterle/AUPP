# O que falta

Em ordem: primeiro a migração para o AUPP API, que é a mais importante; as ideias novas só depois dela.

## 1. AUPP API (banco só no PC, app só tela)

Desenho: `docs/superpowers/specs/2026-12-16-servidor-casa-design.md`.

- [x] Fase 1: servidor Rust, login, WebSocket, os métodos do banco, Histórico, serviço (túnel na virada) (`docs/superpowers/plans/2026-12-16-servidor-casa-fase-1.md`).
- [x] Fase 2: o SQL espalhado em 12 arquivos e as preferências portáteis no servidor.
- [x] Fase 3: trabalhos no servidor (Dinzo a cada 3 h, completa no dia 1º com pendências, carteira 1×/dia, recorrentes, ajuste do dinheiro do dia, backups no R2, relay das APIs).
- [x] Fase 4: Flutter só tela (sem banco nem sync; servidor fora com "Fechar" e "Consultar extrato"; tela de pendências; Extrato sem sincronizar ao entrar).
- [ ] Fase 5: telas prontas — toda conta no Rust (saldos, mês, orçamento, estatísticas, investimentos, impostos); cada tela um pedido só, o Flutter só mostra.
- [x] Fase 6: virada (bancos copiados, serviços ligados, app publicado nos aparelhos, sync antigo desligado). A Laís usa iPhone: o app web instalado pelo navegador, sem os widgets do Android.

## 2. Depois da migração: o app da família

Desenho: `docs/superpowers/specs/2026-12-16-familia-design.md`. Plano: `docs/superpowers/plans/2026-12-16-familia.md`.

- [x] **Lembretes:** cada um é de quem criou, que pode compartilhar com a outra pessoa (aí ela vê, edita e marca como feito). Dia, título e repetição (nenhuma, mensal ou anual). Aparecem no Início junto com as contas a pagar (atrasados e até 7 dias) e como bolinha azul no widget do calendário. Sem notificação.
- [x] **Lista de compras:** uma lista do casal. Cada item só tem nome e se já foi comprado; limpar os comprados de uma vez.
- [x] **Humor do dia:** cada pessoa escolhe um de 6 humores (Estressado, Chateado, Cansado, Dengosinho, Transante, Muito feliz) e, se quiser, uma frase; o Início mostra o humor de hoje de cada um, e no dia seguinte some. Pedido de quem vai usar.
