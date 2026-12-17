# AUPP

Finanças pessoais em Flutter, para Android e Linux. Interface em pt-BR; textos novos direto em português.

Leia só quando a tarefa pedir:
- `private/DINZO.md`: histórico de decisões da integração e do modelo do dinheiro.
- `private/AUVP.md`: conceitos de investimento, antes de mexer em Investimentos, Orçamento ou Carteira e aporte.

## Regras

- **Dados pessoais** ficam em `private/`, ignorada pelo git. Testes e exemplos usam dados inventados.
- **Dados:** ficam só no AUPP API (`server/api`, bancos em `~/.local/share/aupp-api/bancos/<espaço>.db`, `docs/AUPP-API.md`); o app não guarda dados. Esquema novo sobe `bancos::VERSAO` e `SqliteDatabase.version` no mesmo commit.
- **Banco à mão:** serviço `aupp-api` parado, backup antes em `~/Documents/aupp`, mudança registrada em `change_log`; ao ligar de novo, os aparelhos recebem.
- **APIs:** o app só busca dados por API, nunca lendo sites. Serviço novo entra em `docs/APIS.md` e `scripts/check_apis.py`.
- **Testes:** rode só os ligados ao que mudou. `scripts/check-data.sh` confere o banco real numa cópia: use depois de mudar migração ou código que grava dados, não a cada alteração. `scripts/dinzo-audit.sh` compara os dados com tudo o que a Dinzo tem (só leitura): use quando os números não baterem.
- **Commits:** só quando pedido, em Conventional Commits, sem assinatura de IA.
