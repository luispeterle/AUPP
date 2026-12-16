# Servidor de casa — Fase 4: Flutter só tela

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. Ledger: `.superpowers/sdd/2026-12-16-servidor-casa-fase-1/progress.md`.

**Goal:** o app deixa de ter banco, sync e trabalhos próprios: entra pelo servidor de casa, mostra um aviso com "Fechar" e "Consultar extrato" quando ele está fora, mostra as pendências e manda o servidor sincronizar a Dinzo.

**Spec:** `docs/superpowers/specs/2026-12-16-servidor-casa-design.md` (Regras, Flutter, fase 4).

## Global Constraints

- Este branch é o app novo: ele só funciona com o servidor de casa. O app de hoje (master) segue instalado até a virada (fase 6).
- Textos novos em pt-BR, sem notas longas na tela (memória `ui-sem-textos-explicativos`).
- Testes só do que mudou; nada que gaste a cota da Dinzo (servidor e Dinzo falsos).
- `dart format` só nos arquivos mudados.

## Review Focus

- Servidor cai com o app aberto: as telas não travam; o aviso de fora aparece na próxima abertura (a reconexão do `CasaClient` já tenta sozinha).
- Sessão expirada (4401): volta para o login, sem laço.
- Navegador: "Fechar" vai para `https://www.google.com`.
- Pendência resolvida em outro aparelho: some daqui (o `mudou` de `space_prefs`).
- Puxar o Extrato duas vezes seguidas: o servidor roda uma vez por vez (a vez por espaço da fase 3).

---

### Task 1: Sessão de casa e login

- Criar `lib/casa/casa-session.dart`: `CasaSession.login(server, user, password)` → `POST <server>/v1/login` `{user, password, device}` → guarda `casaServidor` (prefs) e o token (`Secrets`, chave `casaToken`), configura o `CasaClient`; também entra no Worker (o login de hoje, para o modo "Consultar extrato"), sem falhar se o Worker não responder. `CasaSession.online()`: `GET /v1/health` com 4 s de limite. `logout()`.
- A tela de login (`lib/hybrid_sync/login-page.dart`) passa a chamar `CasaSession.login`.
- Testes: `login_guarda_o_token_e_liga_o_cliente`, `senha_errada_diz_e_nao_guarda`, `online_falso_com_servidor_fora` (servidor de casa real dos testes, `startCasaServer`).

### Task 2: Início sem banco local

- `lib/main.dart`: sai o modo demonstração, os ganchos do `SqliteDatabase`, a separação por pessoa e o `HybridSync.startup`; sem sessão → login; com sessão e servidor fora → `ServidorForaPage`.
- `lib/shell.dart` `_syncInOrder`: sai `HybridSync.check/monthlyCheck`, `SyncNotices` e a Dinzo automática.
- Teste: o que dá para testar sem subir o app vai na Task 1; aqui, conferir rodando o app no computador apontado para o servidor de casa.

### Task 3: Servidor fora

- Criar `lib/casa/servidor-fora-page.dart`: "Servidor de casa fora do ar", botões "Fechar" (Android/computador: `SystemNavigator.pop`/`exit(0)`; web: `https://www.google.com` na mesma aba) e "Consultar extrato" (só com o login do Worker feito).
- Criar `lib/casa/extrato-dinzo-page.dart`: os lançamentos da Dinzo pelo Worker (`DinzoApi` com a ponte), mês a mês, renomear e trocar categoria na Dinzo.
- Testes de widget: `fechar_no_navegador_vai_para_o_google` (função de saída injetada), `extrato_lista_e_renomeia` (cliente HTTP falso no lugar do Worker).

### Task 4: Pendências

- Criar `lib/casa/pendencias.dart` (`pendencias.listar` / `pendencias.resolver`, recarrega no `mudou` de `space_prefs`) e `lib/casa/pendencias-page.dart`; uma faixa no topo do Shell quando houver alguma ("N esperando você decidir").
- Testes: `lista_e_resolve_pelo_servidor` (servidor real com pendência posta em `space_prefs`), `ja_resolvida_some_sem_erro`.

### Task 5: Extrato sem Dinzo automática

- `CasaClient` passa os avisos `{"ev":"trabalho"}` num stream (`trabalhos`); `lib/casa/casa-trabalhos.dart` com o estado por espaço.
- `records-page.dart`: sem `DinzoAutoSync`; puxar para baixo abre a escolha de recarga (rápida / completa) e chama `trabalho.dinzo`; ao `feito`, recarrega.
- Testes: `aviso_de_trabalho_chega_no_stream`, `puxar_pede_ao_servidor` (CasaClient falso).

### Task 6: O app não grava recorrentes

- `RecurrentRecordService.updateRecurrentRecords`: com o servidor de casa, só devolve as futuras (as passadas o servidor grava).
- Teste: `com_o_servidor_nao_grava_as_passadas`.

### Task 7: Sai o que era do banco local

- Sai: o sync (`lib/hybrid_sync/` menos login e cifra do login), `LocalBlobs` de dados, o modo demonstração, a separação por pessoa (`space-split`), as telas de sync e de backup local nas Configurações.
- `pubspec.yaml`: `sqflite` e `sqflite_common_ffi_web` saem; `sqflite_common_ffi` só nos testes; `sqflite_common` fica (o tipo `Database` do `CasaSql`). O que ainda precisar do `SqliteDatabase` em `lib/` fica registrado como Ruling e sai na fase 5.
- Os testes do código removido saem junto. `flutter analyze` sem erros; os testes que restam rodam ao fim da fase.

## Fim da fase

- `flutter test` dos arquivos mudados; `cargo test`; app do computador aberto no servidor de casa (cópia dos bancos).
- Plano da fase 5.
