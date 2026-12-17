# O que falta

Em ordem: primeiro a migração para o servidor de casa, que é a mais importante; as ideias novas só depois dela.

## 1. Servidor de casa (banco só no PC, app só tela)

Desenho: `docs/superpowers/specs/2026-12-16-servidor-casa-design.md`.

- [x] Fase 1: servidor Rust, login, WebSocket, os métodos do banco, Histórico, serviço (túnel na virada) (`docs/superpowers/plans/2026-12-16-servidor-casa-fase-1.md`).
- [x] Fase 2: o SQL espalhado em 12 arquivos e as preferências portáteis no servidor.
- [x] Fase 3: trabalhos no servidor (Dinzo a cada 3 h, completa no dia 1º com pendências, carteira 1×/dia, recorrentes, ajuste do dinheiro do dia, backups no R2, relay das APIs).
- [x] Fase 4: Flutter só tela (sem banco nem sync; servidor fora com "Fechar" e "Consultar extrato"; tela de pendências; Extrato sem sincronizar ao entrar).
- [ ] Fase 5: telas prontas — toda conta no Rust (saldos, mês, orçamento, estatísticas, investimentos, impostos); cada tela um pedido só, o Flutter só mostra.
- [ ] Fase 6: virada (bancos copiados, serviços ligados, app publicado nos aparelhos, sync antigo desligado).

## 2. Depois da migração: o app da família

- [ ] **Lembretes:** criar lembretes que aparecem no Início junto com os de contas a pagar, e no widget do calendário como uma bolinha azul no dia.
- [ ] **Lista de compras:** compartilhada entre as pessoas do espaço, marcando o que já foi comprado.
- [ ] **Humor do dia:** a pessoa diz como está o humor dela, e a outra vê no Início. Pedido de quem vai usar.
