# AUPP com o banco só no servidor de casa

Data: 16/12/2026. Decisões do Luis nesta conversa; o que está marcado **(a confirmar)** ainda não foi decidido por ele.

## O que muda

Hoje cada aparelho tem o seu banco SQLite e o HybridSync junta todos pelo R2 da Cloudflare (pedaços, merge de três vias, conferência mensal, avisos). Isso sai inteiro.

Passa a existir **um banco só, no PC de casa** (o mesmo que já é o servidor do Aratraz, com Cloudflare Tunnel e serviços do systemd), dentro de um **servidor em Rust**. O Flutter vira só tela: não tem banco, não guarda dado, não faz merge; pede ao servidor e mostra. Self-hosted é obrigatório: sem o servidor de casa o app não funciona, a não ser o modo "Consultar extrato" (abaixo).

## Regras

- **Sem criptografia no servidor** (decisão do Luis, 16/12): o banco no PC é legível, nada de chave por espaço nem cifra de pedaço; o que trafega vai pelo TLS do túnel com o token da sessão. **Só o backup que sai de casa (R2) é cifrado.**

- **Toda conta no Rust** (decisão do Luis, 16/12): saldos, totais do mês, orçamento, estatísticas, investimentos, impostos, dinheiro do dia, faturas… tudo calculado no servidor. O Flutter só mostra o que chega pronto: cada tela pede uma vez e recebe o que vai desenhar ("mastigado"), sem regra de negócio no app.
- **Banco só no servidor.** Nada de sqflite, SQLite no navegador, LocalBlobs de dados, cópia local, base de merge, pedaços ou `aupp_sync.enc` no app. O que o Flutter guarda é só preferência de tela do aparelho (tema, ordem de lista) e o token da sessão.
- **Tudo que grava dado roda no servidor:** lançamentos à mão, sincronização da Dinzo, recorrentes, ajuste do dinheiro do dia, carteira de investimentos, backups.
- **Laís** usa o mesmo servidor; o espaço dela (`p-de9c87fc`) fica legível no PC (ela concordou). Cada sessão só vê os espaços do seu usuário.
- **Servidor fora** (ao abrir ou logar): aviso "Servidor de casa fora do ar" com duas opções:
  - **Fechar:** no Android e no computador fecha o app; no navegador vai para `https://www.google.com`.
  - **Consultar extrato:** lista os lançamentos direto da Dinzo (pelo Worker da Cloudflare, que tem a chave), mês a mês. Dá para ver, renomear e trocar a categoria do lançamento na Dinzo; quando o servidor volta, a sincronização da Dinzo traz a mudança para o banco. O resto do app fica totalmente desligado; a página de Investimentos também, sem reserva.
- **Dinzo automática no servidor:**
  - a cada **3 horas**, sincronização rápida;
  - **todo dia 1º**, sincronização completa (tudo o que a Dinzo tiver); o que precisar de decisão (conflito, duplicado, revisão) vira **pendência**, que aparece em qualquer tela do app para ele escolher;
  - carteira de investimentos **1 vez por dia**, de manhã.
- **Extrato** não dispara mais sincronização da Dinzo ao entrar. Puxar para baixo abre a tela de recarregar que já existe (1 ano ou rápido) e manda o servidor rodar; nada disso fica automático no aparelho.
- **APIs públicas** de mercado: as que liberam CORS e não têm chave o navegador chama direto (Banco Central, CoinGecko, Kraken, mempool); brapi (chave), Dinzo (chave) e as sem CORS (Yahoo, CVM, SEC, OpenFIGI) passam pelo servidor de casa, que sai pelo IP de casa.

## Velocidade (medido em 16/12)

| | Tempo |
|---|---|
| Saldo de todas as carteiras (banco real, 2226 lançamentos) | 2,4 ms |
| Gastos por categoria no mês | 0,1 ms |
| Últimos 200 lançamentos | 3 ms |
| Ida e volta até este PC pelo túnel | 115 a 145 ms |

O banco tem 1,3 MB e fica inteiro na memória. A rede é 50 a 1000 vezes mais lenta que a consulta, então:

- **Fica SQLite** (rusqlite, WAL, `cache_size` para caber tudo, `prepare_cached`). NoSQL não ganharia nada visível, perderia somas e agrupamentos e impediria levar o banco atual como está (mesmo esquema, mesmos scripts de conferência).
- O que importa é **poucas idas e voltas**: uma conexão WebSocket aberta o tempo todo (sem novo TLS por pedido), pedidos em paralelo nela, e o servidor **empurrando** "mudou" para as telas recarregarem. As telas mais usadas (Início, Extrato) ganham um pedido que traz a tela inteira de uma vez, quando a medida mostrar que vale.

## Partes

### Servidor `aupp-casa` (Rust, `server/casa/`)

Mesma pilha do Aratraz, que já roda nesta máquina: axum 0.8 (`ws`), tokio, rusqlite 0.39 (`bundled`, `preupdate_hook`), reqwest, serde, tracing, sha2.

- Escuta só em `127.0.0.1:7450`. O endereço público é `CASA_HOST` (em `private/sync.env`, nunca no git), por um túnel próprio `aupp-casa` do `cloudflared`.
- Pasta de dados `AUPP_DADOS` (padrão `~/.local/share/aupp-casa/`):
  - `bancos/<espaço>.db`: um banco por espaço, o esquema de hoje (versão 39) como ponto de partida; migrações daqui para frente só no servidor (`server/casa/migrations/NNNN_*.sql`, `PRAGMA user_version`);
  - `casa.db`: sessões, pendências da Dinzo, estado dos trabalhos (última sincronização etc.);
  - `usuarios.json`: o mesmo formato de `private/web_users.json` (`{usuário: {auth, scopes, keys}}`).
- Serviços do systemd do usuário: `aupp-casa` e `aupp-casa-tunel`, como os do Aratraz (`Restart=always`, linger ligado).
- Os segredos (chave da Dinzo, token da brapi, contato da SEC, token de backup no R2) ficam em `~/Drive/AUPP/segredos/`, fora do git.

### Protocolo

- `POST /v1/login`: o app manda `{user, password, device}` (pelo TLS do túnel) e o servidor faz a conta que o app fazia: `auth` = PBKDF2 da senha (`login-crypto.dart`: 600 mil voltas, sal `aupp-login:<usuário>`, HMAC com o rótulo `auth`), comparado com o `sha256(auth)` guardado. O celular deixa de gastar cerca de 1,7 s no login; os usuários continuam os mesmos (`usuarios.json` igual ao `USERS` do Worker). O antigo `{user, auth}` continua aceito. Resposta `{token, scopes, expires}`; as sessões ficam em `casa.db` (hash do token, usuário, escopos, validade de 365 dias no app e 30 no navegador, e a marca da senha, para trocar a senha derrubar a sessão).
- `GET /v1/ws`: WebSocket com `Sec-WebSocket-Protocol: aupp, <token>`.
  - pedido: `{"id": 7, "s": "eu", "m": "records.interval", "a": {...}}`;
  - resposta: `{"id": 7, "r": ...}` ou `{"id": 7, "e": {"code": "...", "msg": "..."}}`;
  - empurrado pelo servidor: `{"ev": "mudou", "s": "eu", "t": ["records", "wallets"]}`, e o andamento dos trabalhos (`{"ev": "trabalho", ...}`).
- As linhas vão como o SQLite devolve (os mesmos mapas que os modelos já leem em `fromMap`), em JSON; número decimal é lido no Dart como `num` e convertido.
- `/v1/ext/<host>/...`: o relay das APIs públicas, saindo pelo IP de casa.

### Histórico (change_log)

O servidor grava o Histórico, não o app: cada pedido de gravação leva o nome do aparelho, e um `preupdate_hook` do SQLite pega o antes e o depois de cada linha mudada naquele pedido, com as mesmas regras de `lib/services/database/change-log.dart` (só os campos que mudaram, `dinzo_snapshot` fora, acima de 20 linhas vira contagem). O que os trabalhos automáticos gravam não entra, como hoje.

### Worker da Cloudflare (fica, menor)

- Serve o app web (`WEB_HOST`), para o aviso de servidor fora aparecer mesmo com o PC desligado.
- `/v1/login` e `/v1/dinzo/...` continuam, só para o modo "Consultar extrato".
- O R2 guarda os backups diários **cifrados** que o servidor de casa envia (AES-256-GCM, como os de hoje: o código de `DailyBackup` e `SealedSnapshot` vai para o Rust). Os arquivos do sync antigo ficam como arquivo morto.
- Saem: pedaços, avisos (Durable Object `Notices`), `/v1/s/<espaço>/files` para o sync.

### Flutter

- `ServiceConfig.database` deixa de ser `SqliteDatabase` e vira `CasaDatabase`: os mesmos 68 métodos de hoje (mesmos nomes e tipos), cada um um pedido ao servidor. As telas não mudam por causa disso.
- O SQL espalhado fora da camada de banco (12 arquivos: `space-prefs`, `change-log`, `asset-lots`, `person-view`, `daily-money`, `dinzo-sync-service`, `split-payment`, `space-split`, `dinzo-duplicates`, `synced-blob`, migrações, `local-blobs`) vira pedido ao servidor ou vai para o servidor junto com a lógica que grava.
- `ReloadOnDataChange` passa a ouvir o `mudou` do servidor.
- Saem: `lib/hybrid_sync/` (menos o login), sqflite, `sqflite_common_ffi`, `sqflite_common_ffi_web`, `LocalBlobs` para dados, o modo demonstração (sai do app novo; se fizer falta, volta como um espaço `demo` no servidor, com dados inventados).
- As preferências que hoje viajam no sync (`dinzoConfig`, `dailyBanks`, `dailyProducts`, `empresas`, `pessoas`, `assetNotes`, `portfolioDiagram`, `disguiseEnabled`, `dinzoCompletoMes`) passam para `space_prefs` no servidor. A ordem das listas fica no aparelho.

## Fases (cada uma com plano próprio)

1. **Servidor base e o banco no servidor:** crate, login, sessões, WebSocket, os 68 métodos, Histórico, empurrar "mudou", serviço e túnel. O Flutter ganha `CasaDatabase` atrás de uma opção. Pronto quando o app do computador, apontado para o servidor com uma cópia do banco, funciona igual ao de hoje para tudo que é feito à mão (sem Dinzo), e um teste de paridade mostra que cada leitura devolve o mesmo que o SQLite local.
2. **O resto do SQL:** os 12 arquivos acima, as preferências portáteis, a carteira e os caches da Dinzo no banco.
3. **Trabalhos no servidor:** Dinzo (3 em 3 horas, completa no dia 1º, pendências), recorrentes, ajuste do dinheiro do dia, carteira diária, backups no R2, relay das APIs. A lógica da Dinzo (`dinzo-sync-engine`, `dinzo-sync-service`, `daily-money`, `person-sync`, `split-payment`) é portada para Rust com os testes de hoje como gabarito.
4. **Flutter só tela:** tirar banco, sync e arquivos de dados; tela de servidor fora com "Fechar" e "Consultar extrato"; tela de pendências; Extrato sem sincronização ao entrar e puxar para baixo abrindo a recarga.
5. **Telas prontas:** cada tela (Início, Extrato, Orçamento, Carteiras, Estatísticas, Investimentos e suas fichas, Impostos) ganha um pedido que devolve tudo calculado; a lógica de cálculo do Dart (`lib/investments`, `lib/statistics`, `lib/dashboard`, `lib/budget`…) é portada para o Rust com os testes como gabarito, e sai do app.
6. **Virada:** todos os aparelhos em dia, os bancos de `~/Documents/aupp/` copiados para `bancos/` (com backup antes), serviços ligados, app publicado no Android, no computador e na web; o sync antigo desligado no Worker.

Até a virada, o app de hoje continua funcionando como está.
