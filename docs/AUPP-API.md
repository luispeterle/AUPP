# AUPP API

O banco do AUPP mora num servidor em Rust (`server/api`, binário `aupp-api`) neste PC; os aparelhos só pedem, por uma conexão WebSocket aberta. Desenho: `docs/superpowers/specs/2026-12-16-servidor-casa-design.md`.

## Onde fica cada coisa

| O quê | Onde |
|---|---|
| Imagem | `localhost/aupp-api:atual` (e `:<versão>`), do `server/api/podman/Containerfile` |
| Dados (`AUPP_DADOS`) | `~/.local/share/aupp-api/` |
| Um banco por espaço | `~/.local/share/aupp-api/bancos/<espaço>.db` |
| Sessões | `~/.local/share/aupp-api/servidor.db` |
| Usuários | `~/.local/share/aupp-api/usuarios.json`: `{usuário: {auth, scopes, nome}}`, com o `auth` em Argon2id (PHC, 64 MiB, 3 passadas, 4 faixas, sal próprio). O `USERS` do Worker (`private/web_users.json`) guarda outro `auth`: o SHA-256 do que o app deriva (`LoginKeys.auth`). `dart run tool/web_user.dart <usuário> <espaço>... < senha` imprime os dois; `aupp-api --hash-senha < senha`, só o do servidor |
| Contêineres (Podman sem root) | `aupp-api` (publica só `127.0.0.1:7450`) e `aupp-tunel`, unidades do Quadlet em `server/api/podman/`, instaladas em `~/.config/containers/systemd/`; sobem no boot (linger). Usuário do PC, sistema só de leitura, sem capacidades, só a pasta dos dados (`/dados`) e os segredos (só leitura). O servidor escuta em `AUPP_ESCUTA` (padrão `127.0.0.1`; `0.0.0.0` no contêiner). Lê o sync dos livros pela rede `livros-aupp` (`AUPP_CROSSPOINT=http://livros-sync:8080/sync`), que a instalação dos livros cria |
| Certificado e credenciais do túnel | `~/.config/aupp/segredos/cloudflared/` (`cert.pem`, `aupp-api.json`) |
| Endereço público | `API_HOST` em `private/sync.env` |

## Instalar ou atualizar

```bash
scripts/api-install.sh
```

Gera a imagem, instala as unidades e reinicia o servidor; espera o `/v1/health`. Não mexe nos bancos. `scripts/podman-fumaca.sh` confere uma imagem antes (servidor de teste com as travas da produção). Voltar uma versão: `podman tag localhost/aupp-api:<versão anterior> localhost/aupp-api:atual && systemctl --user restart aupp-api`. Log: `journalctl --user -u aupp-api -f`.

## Primeira vez

1. Os usuários em `~/.local/share/aupp-api/usuarios.json` (`tool/web_user.dart`, acima).
2. Os bancos em `~/.local/share/aupp-api/bancos/<espaço>.db` (de um backup, abaixo).
3. Os segredos em `~/.config/aupp/segredos`: `dinzo.txt`, `brapi.txt`, `sec.txt`, `worker.txt`, `r2.txt`, `chaves/<espaço>.txt`, para Livros, `crosspoint/<usuário>.txt` e, para os avisos, `ntfy.json`.
4. O túnel, uma vez:

   ```bash
   cloudflared tunnel create --credentials-file ~/.config/aupp/segredos/cloudflared/aupp-api.json aupp-api
   cloudflared tunnel route dns aupp-api "$API_HOST"
   cp ~/.cloudflared/cert.pem ~/.config/aupp/segredos/cloudflared/
   systemctl --user start aupp-tunel
   curl -s "https://$API_HOST/v1/health"   # ok
   ```

## No app

As compilações (`scripts/deploy-linux.sh`, `scripts/build-apk.sh`, `server/sync/deploy.sh`) levam `AUPP_API` e `AUPP_SERVER` de `private/sync.env`. O app pede usuário e senha na primeira vez.

## Quem grava onde

Cada usuário grava só no próprio espaço (o primeiro dos seus escopos) e no `global`; o espaço de outra pessoa ele só lê: os métodos de dados rodam com o SQLite em `query_only` e as edições na Dinzo e as pendências respondem `negado`. O app mostra o espaço de outra pessoa e a visão de todos juntos sem os botões de editar (`Spaces.viewOnly`).

## O que todo espaço tem

Ao abrir os bancos, o servidor confere cada espaço de pessoa (não o `global`) e cria só o que falta, registrado no histórico como `servidor`: as categorias da Dinzo como o app cria num banco novo (`dinzoDefaultCategories`; a lista do Rust, em `server/api/src/padroes.rs`, tem um teste que a compara com a do app), a carteira padrão, a do dinheiro em papel (marcada em `cashWallet`), a reserva de emergência e a de investir. Sem carteiras escolhidas para o total (`totalWallets`), escolhe a padrão e a do dinheiro em papel: as duas são dinheiro de gastar, não caixinha. O que já existe fica como está; uma dessas carteiras arquivada volta na próxima vez.

## Dinzo

O servidor sincroniza cada espaço com as escolhas dele (`dinzoConfig`, `dailyBanks`, `dailyProducts`); quem é quem (`pessoas`) vem do `global` (sem ele, do espaço principal). Tudo o que o app pede da Dinzo passa pelo servidor, com a chave dele: quem entra sem a ponte edita igual.

A sincronização nunca apaga um lançamento porque a transação sumiu da Dinzo (ela às vezes perde transações que o banco mandou): o lançamento fica, com a tag `Sumiu da Dinzo` e o dia no vínculo (`"gone"`), e vira aviso no registro; se a transação volta, a marca sai. Só sai do Extrato, sem perguntar, o que uma regra do app tira com a transação ainda lá (investimento, pagamento de fatura…); editado aqui, vira pendência. A cada sincronização, cada conta corrente é conferida (`dinzo/conferencia.rs`): o saldo da Dinzo menos as transações desde a base (`estado_espaco`, `conferencia`) não pode mudar; mudou e continuou igual na seguinte, aviso com a diferença. O registro de cada sincronização (`trabalho.registro`) é o Histórico de sincronizações do app; com aviso, o resultado é `avisos`.

| Método | Faz |
|---|---|
| `dinzo.renomear` (`id`, `titulo`), `dinzo.categoria` (`id`, `nome`, `pai`) | muda a transação na Dinzo; só a de um lançamento do espaço |
| `dinzo.categorias` | as categorias da Dinzo |
| `dinzo.assinatura` (`id`, `nome`; vazio volta ao da Dinzo) | o nome dado a uma assinatura do painel do espaço (`dinzo:assinaturas:nomes`); vale também depois da próxima busca |
| `trabalho.carteira` | busca painel, posições e conexões e guarda no espaço; o painel só com as contas da pessoa do espaço |

## Família

Quem tem o escopo `global` em `usuarios.json` é família, e tudo o que é de todos mora no espaço `global` (um banco só dele, que o servidor cria quando alguém tem o escopo; o agendador só faz o backup dele): a família e quem é quem na Dinzo (`pessoas`). Ao criar, o servidor leva para lá essas chaves de onde estavam. Sem `global`, a família é quem divide um espaço (fora `dinzo`), no primeiro que a pessoa divide com alguém. Os escopos valem como estão no arquivo: dar ou tirar um espaço não pede para entrar de novo. O nome que aparece no app é o `nome` do usuário no arquivo (sem ele, o usuário com maiúscula). Os métodos não usam o espaço do pedido: tudo fica nas `space_prefs` do espaço da família (`familia:lembretes`, `familia:compras`, `familia:humor`, `familia:perfis`), e cada mudança avisa os aparelhos com a tabela `familia`. Código em `server/api/src/familia/`.

| Método | O quê |
|---|---|
| `familia.pessoas`, `familia.inicio` | quem é a família, cada um com o emoji e a cor do perfil (`familia.pessoas` traz também as `opcoes`); tudo o que o Início mostra num pedido |
| `familia.perfil` (`emoji`, `cor`) | o perfil de quem pede (`familia:perfis`): emoji vazio volta à inicial, cor é uma das `opcoes`; sem escolher, cada um tem uma cor pela ordem dos usuários |
| `lembretes.listar`, `salvar`, `feito`, `apagar`, `dias`, `ocorrencias` | os do usuário e os compartilhados com ele; `feito` devolve como era, para desfazer com `salvar`; `dias` (widget) e `ocorrencias` (calendário do app) contam os dias da série entre `de` e `ate`, e `ocorrencias` traz cada um com o seu dia em `ocorrencia` e o `dia` em aberto de sempre |
| `compras.listar`, `adicionar` (`nome`, `valor`), `marcar`, `editar` (`id`, `nome`, `valor`), `apagar`, `mover`, `limpar`, `ordenar` (`ids`) | os itens de uma lista (`lista`; sem ela, o Mercado), na ordem guardada: entram no fim, `ordenar` muda (quem não veio em `ids` fica depois) e marcar não mexe; `valor` é opcional (zero ou sem ele, nenhum; em `editar`, sem a chave fica como estava e `null` tira). `listar` traz também as listas com quantos itens abertos e o `total` dos valores (`todos` e o que `falta` comprar; sem valor, `null`) |
| `compras.nova_lista`, `renomear_lista`, `apagar_lista`, `ordenar_listas` (`ids`) | as listas do casal (`familia:compras:listas`); o Mercado é a de sempre, a do Início, e não se apaga. Nas abas vêm por `grupo` de quem pede (0 o Mercado, 1 as de todos, 2 as dele, 3 as dos outros) e, dentro dele, na ordem guardada, que é uma só para todos; `ordenar_listas` muda essa ordem só nas dele e nas de todos. `so_minha` faz a lista ser só de quem pede (`dona`): todos veem, com o perfil dela na aba, e o app trava a lista para os outros (`travada`); o servidor só não deixa outro mudar de quem ela é, e o Mercado é de todos |
| `caixinhas.listar`, `disponiveis`, `vinculavel` (`id`, `sim`), `vincular` (`id`, `outra_espaco`, `outra_id`) | as caixinhas vinculadas (`familia:caixinhas`; `espaco`: o das carteiras da tela, um dos do usuário; mudar só no espaço em que ele grava): cada um marca as suas vinculáveis, outro da família vincula uma dele a uma delas, e os dois veem o saldo da outra ponta e o `total`. Uma caixinha tem um vínculo só, e vinculada não deixa de ser vinculável |
| `humor.definir`, `humor.hoje` | o de hoje (dia de São Paulo) de cada um; os humores (número, emoji e nome) vêm do servidor em `humores`, na ordem da tela; o número gravado não muda quando entra um novo |

## Livros

A leitura do crosspoint-sync (o Docker do `~/Documents/GitHub/books-sync`), em `server/api/src/livros/`. O AUPP API pede à API dele (`AUPP_CROSSPOINT`, padrão `http://localhost:8084/sync`, a porta do `livros-admin`), faz as contas do painel e devolve cada tela pronta: `livros.inicio`, `livros.biblioteca`, `livros.livro`, `livros.estatisticas`, `livros.dia` (o resumo de um dia, o cartão do topo das Estatísticas: tempo, páginas e cada livro com as sessões medidas pelo X3, de `stats/sessions/export`), `livros.linha_do_tempo`, `livros.grifos`, `livros.capa`, `livros.widget` e `livros.compartilhar` (o card de estatísticas para compartilhar: semana, mês ou ano). As edições usam as mesmas rotas do painel: `livros.status`, `livros.info` (título e autor), `livros.juntar`, `livros.meta`, `livros.apagar_grifo` e `livros.nota_grifo`. Depois de uma edição, a memória da pessoa é apagada. O card do Início vem dentro do `familia.inicio`, com no máximo 1,5 s de espera. Toda resposta traz `situacao`: `ok`, `sem_conta` ou `fora_do_ar`.

- **Conta de cada um**: `~/.config/aupp/segredos/crosspoint/<usuário do AUPP>.txt` com `usuario:senha` do sync (a linha `sync` de `books-sync/deploy/secrets/credentials.txt`). Sem o arquivo, a pessoa não vê Livros. A conta sai só da sessão.
- **Tempo de leitura**: vem pronto do `stats/summary`, que soma os aparelhos (Kindle e X3). A soma por aparelho depende do patch do books-sync (`deploy/sync/`).
- **Respostas** ficam 60 s na memória; **capas**, 7 dias em `~/.local/share/aupp-api/capas/<usuário>/<doc>` (baixadas do endereço que o crosspoint informa).
- **Widgets**: `GET /v1/livros/widget` com `Authorization: Bearer <token da sessão>`, para o widget Android buscar sozinho.

## Avisos no celular (ntfy)

Pelo ntfy.sh público, um tópico por pessoa: o nome do tópico é o segredo (quem souber lê os avisos), então o texto
leva só nomes, nunca valor. No celular, o app ntfy (Play Store ou App Store), "+" e o nome do tópico (o que vem depois
de `ntfy.sh/`).

- **Aviso do dia** (`server/api/src/avisos.rs`, trabalho `avisos` às 8 h; com o PC desligado às 8 h, quando ele voltar):
  para cada usuário com tópico em `~/.config/aupp/segredos/ntfy.json` (`{"usuário": "https://ntfy.sh/<tópico>"}`), os
  lembretes do dia que ele vê (dele e os compartilhados) e os boletos e Pix que vencem hoje no espaço dele (o primeiro
  escopo). Sem nada no dia, sem aviso. Faturas de cartão e assinaturas ainda não (o painel delas é calculado no app).
- **Vigia** (`scripts/vigia.py`, timer `aupp-vigia` a cada 5 min, instalado por `scripts/install-vigia.sh`): no PC,
  fora dos contêineres, confere os endereços públicos de `vigia.json` nos segredos (`{"para": "<usuário do
  ntfy.json>", "alvos": {"nome": "url"}}`; vivo = status abaixo de 500) e avisa depois de 2 falhas seguidas, e na
  volta. Avisa de um serviço morto ou do túnel caído, não do PC desligado. Não roda no Worker: o ntfy.sh grátis conta
  a cota por IP, e a da Cloudflare chega esgotada (429), com conta grátis também. Estado em
  `~/.local/state/aupp/vigia.json`; à mão: `python3 -I scripts/vigia.py`.

## Status (o botão)

Na tela de servidor fora e em Ajustes, "Status" confere na hora, só quando tocado (`lib/api/status-servidores.dart`):
o Worker pede cada endereço do segredo `ALVOS` (`{"nome": "url"}`, `npx wrangler secret put ALVOS` em `server/sync`)
de dentro da Cloudflare (`GET /v1/status`, com login) e diz onde parou: 502 ou 504, o serviço parado no PC com o
túnel de pé; 530, o túnel parado; todos sem túnel, o PC desligado ou sem internet. O app mostra também o aparelho
(com internet se alguém respondeu), da Cloudflare só os incidentes abertos (a página de status dela) e o Worker pelo
`/v1/health`; sem o login do Worker, o AUPP direto do aparelho.

## Backups

Um por dia, de madrugada, por espaço, cifrado com a chave do espaço, no R2 pelo Worker (`aupp_backup_<dia>_servidor.enc`). O Worker não deixa apagar um backup com menos de 90 dias. Para abrir: PBKDF2-SHA256 da chave com o `salt` e `iter` do arquivo, AES-256-GCM com o `header` como dado associado, gzip; dentro, 4 bytes com o tamanho das preferências, elas e o banco.

## Trocar de máquina

Instalar `podman` e `passt` e ligar o linger (`loginctl enable-linger`) na máquina nova. Parar os dois contêineres (`systemctl --user stop aupp-tunel aupp-api`), copiar `~/.local/share/aupp-api/` inteira e a pasta dos segredos, instalar com `scripts/api-install.sh` e ligar o túnel na máquina nova: o endereço público passa a apontar para ela sem mexer no DNS.

## Se o PC morrer

O que está fora do PC e volta sozinho:

| O quê | Onde |
|---|---|
| Código | o repositório no GitHub |
| `private/` (endereços, usuários do Worker, chave de assinatura do APK, `build.env`) e `~/.config/aupp/segredos` (tokens, chaves dos espaços, túnel) | fora do git, numa pasta sincronizada com outro aparelho |
| Bancos | o backup diário de cada espaço no R2 (os 30 últimos; ver Backups) |

O que só existe no PC e se perde: `~/.local/share/aupp-api/` (os bancos desde o último backup, as sessões dos aparelhos, `usuarios.json` e as capas). Não há comando para abrir o backup do R2: só a receita em Backups.

Na máquina nova, nesta ordem:

1. Instalar `podman`, `passt`, `cloudflared`, `sqlite3`, o Flutter e o Rust; `loginctl enable-linger $USER`, para os contêineres subirem no boot sem login.
2. Clonar o repositório, trazer `private/` e a pasta dos segredos, e rodar `scripts/link-private.sh`.
3. Instalar os livros primeiro (`books-sync`, `deploy/podman-instalar.sh`): eles criam a rede `livros-aupp`, e sem ela o `aupp-api` não sobe.
4. Os usuários em `~/.local/share/aupp-api/usuarios.json`, com `tool/web_user.dart` (acima), e os bancos em `~/.local/share/aupp-api/bancos/<espaço>.db`, abertos do backup.
5. `scripts/api-install.sh`: gera a imagem, instala `aupp-api` e `aupp-tunel` e sobe os dois. O túnel usa as credenciais da pasta dos segredos: o endereço público volta sem mexer no DNS.
6. Os aparelhos entram de novo (as sessões ficaram no PC antigo).
7. O vigia: `scripts/install-vigia.sh` (precisa de `vigia.json` e `ntfy.json` nos segredos).
8. Os apps: a web e o Worker com `server/sync/deploy.sh`, o APK com `scripts/build-apk.sh` (instalar com `adb install -r`) e o Linux com `scripts/deploy-linux.sh`. A web vai antes do APK.

Conferir: `curl -s http://127.0.0.1:7450/v1/health` e o mesmo no endereço público respondem `ok`; `podman ps` mostra `aupp-api` e `aupp-tunel`.

## Tempo de cada tela

Medido em 16/12/2026 no próprio PC (sem o túnel), banco real, com o `medir.mjs` da sessão:

| Pedido | Tempo | Itens | Na rede |
|---|---|---|---|
| `getAllRecords` (banco frio) | 924 ms | 2226 | 194 KB (gzip de 1,4 MB) |
| `getAllRecordsInInterval` (um mês) | 2 ms | 71 | 10 KB |
| `getAllWallets` | 2,7 ms | 15 | 3 KB |
| `getAllCategories` | 1 ms | 127 | 4 KB |
| os 8 pedidos acima em paralelo (banco quente) | 34 ms | | |

Pelo túnel soma a ida e volta (115 a 145 ms medidos até este PC). Falta medir de fora com o app.
