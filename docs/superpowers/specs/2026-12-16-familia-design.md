# O app da família: lembretes, lista de compras e humor do dia

Ideias da seção 2 do `TODO.md`, com as escolhas do usuário em 16/12/2026.

## Quem é a família

A família de um usuário são os usuários que têm com ele algum espaço em comum (fora o escopo `dinzo`). O **espaço da família** é o primeiro desses espaços na lista de escopos do usuário; quem não divide espaço com ninguém usa o primeiro espaço dele. Hoje: Luis (`eu`, `p-de9c87fc`) e Laís (`p-de9c87fc`) → espaço da família `p-de9c87fc` para os dois.

O nome de cada pessoa vem do campo opcional `nome` em `usuarios.json`; sem ele, o usuário com a primeira letra maiúscula.

## Onde fica

Tudo no AUPP API, nas `space_prefs` do espaço da família, em três chaves JSON: `familia:lembretes`, `familia:compras`, `familia:humor`. Só o servidor escreve nelas, cada mudança numa transação (dois aparelhos ao mesmo tempo não perdem nada). Entram no backup diário do espaço no R2. Toda mudança avisa os aparelhos do espaço da família com a tabela `familia`.

## Lembretes

- Cada lembrete tem dono (quem criou): título, dia, repetição (`nunca`, `mensal`, `anual`) e se é **compartilhado**.
- O dono vê os seus. Compartilhado: a outra pessoa da família também vê, edita e marca como feito; só o dono apaga ou deixa de compartilhar.
- Marcar como feito: sem repetição, o lembrete sai; com repetição, vai para a próxima vez, contada do dia em que começou (31/jan mensal: 28/fev, 31/mar, 30/abr).
- No Início, junto com as contas a pagar (a seção passa a se chamar "Próximos"), os abertos até 7 dias à frente e os atrasados, por data.
- No widget do calendário, uma bolinha azul nos dias com lembrete aberto.
- Sem notificação.

## Lista de compras

Uma lista do casal (no espaço da família). Item: nome e comprado. No Início, um cartão abaixo do humor com até 5 itens não comprados (marcar ali tira o item do cartão), "e mais N" quando passa disso e um "+" que abre um diálogo para adicionar; a lista inteira abre numa folha de baixo. Adicionar, marcar e desmarcar, apagar, limpar os comprados. Os não comprados primeiro (na ordem em que entraram), depois os comprados. Repetir o nome de um item ainda não comprado não cria outro.

## Humor do dia

Cada pessoa escolhe uma de 5 carinhas (1 a 5) e, se quiser, uma frase (até 140 caracteres). No Início aparece o humor de hoje de cada pessoa da família; no dia seguinte some. Sem histórico. "Hoje" é o dia em São Paulo.

## Topo do Início

Um pouco mais baixo (300 → 270 no celular, 240 → 220 na tela larga) e sem a linha "hoje … · … para investir" embaixo do saldo.

## Regras do projeto que valem aqui

- A conta e as regras ficam no Rust; o Flutter só mostra o que o servidor manda pronto.
- Interface em pt-BR, sem textos explicativos longos; controles compactos na linha do título.
