# AUPP API

O banco do AUPP mora num servidor em Rust (`server/api`, binário `aupp-api`) neste PC; os aparelhos só pedem, por uma conexão WebSocket aberta. Desenho: `docs/superpowers/specs/2026-12-16-servidor-casa-design.md`.

## Onde fica cada coisa

| O quê | Onde |
|---|---|
| Binário | `~/Documents/AuppApi/aupp-api` |
| Dados (`AUPP_DADOS`) | `~/.local/share/aupp-api/` |
| Um banco por espaço | `~/.local/share/aupp-api/bancos/<espaço>.db` |
| Sessões | `~/.local/share/aupp-api/servidor.db` |
| Usuários | `~/.local/share/aupp-api/usuarios.json` (o mesmo formato de `private/web_users.json`) |
| Serviços do systemd | `aupp-api` (porta 7450, só em 127.0.0.1) e `aupp-api-tunel` |
| Certificado e credenciais do túnel | `~/.config/aupp/segredos/cloudflared/` (`cert.pem`, `aupp-api.json`) |
| Endereço público | `API_HOST` em `private/sync.env` |

## Instalar ou atualizar

```bash
scripts/api-install.sh
```

Compila, instala o binário e reinicia o serviço. Não mexe nos bancos.

## Primeira vez

1. Os usuários: `cp private/web_users.json ~/.local/share/aupp-api/usuarios.json`.
2. Os bancos: com o app fechado, **cópia** (nunca mover) de cada banco para `bancos/`:
   `cp ~/Documents/aupp/movements.db ~/.local/share/aupp-api/bancos/eu.db` e o de cada outro espaço com o nome dele.
3. O túnel, uma vez (precisa do navegador):

   ```bash
   cloudflared tunnel login              # escolher a zona do domínio do AUPP
   cloudflared tunnel create aupp-api
   cloudflared tunnel route dns aupp-api "$API_HOST"
   mkdir -p ~/.config/aupp/segredos/cloudflared
   mv ~/.cloudflared/cert.pem ~/.config/aupp/segredos/cloudflared/
   mv ~/.cloudflared/<id do túnel>.json ~/.config/aupp/segredos/cloudflared/aupp-api.json
   systemctl --user enable --now aupp-api-tunel
   curl -s "https://$API_HOST/v1/health"   # ok
   ```

## Usar no app (fase 1, antes da virada)

Sem a opção, o app usa o banco local como sempre. Para apontar um app para o servidor:

- compilar com `--dart-define=AUPP_API=https://$API_HOST`, ou gravar a preferência `apiServidor`;
- o token da sessão no cofre do sistema (`apiToken`): `curl -s -XPOST https://$API_HOST/v1/login -H 'content-type: application/json' -d '{"user":"…","auth":"…","device":"app"}'`, onde `auth` é o que o login do app deriva da senha. O login de verdade pelo app vem na fase 4.

## Trocar de máquina

Parar os dois serviços, copiar `~/.local/share/aupp-api/` inteira e a pasta dos segredos, instalar com `scripts/api-install.sh` e ligar o túnel na máquina nova: o endereço público passa a apontar para ela sem mexer no DNS.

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
