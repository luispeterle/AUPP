//! O que o servidor faz sozinho (`dinzo-auto-sync.dart` e o resto que o app fazia ao abrir): a Dinzo rápida a cada
//! 3 h, a completa uma vez por mês, a carteira uma vez por dia (de manhã), as recorrentes que venceram e o aviso do
//! dia pelo ntfy (às 8 h, no espaço `global`, [crate::avisos]). Um trabalho
//! por vez em cada espaço; o que atrasou (o PC desligado) roda uma vez só quando volta.

use std::collections::HashMap;
use std::path::Path;
use std::sync::Arc;

use chrono::{Datelike, Local, NaiveDate, NaiveDateTime, Timelike};
use parking_lot::Mutex;
use rusqlite::{Connection, OptionalExtension};
use serde_json::{Value, json};

use crate::Estado;
use crate::bancos::Erro;
use crate::dinzo::api::Dinzo;
use crate::dinzo::aplicar::{self, Contexto, ParaAplicar};
use crate::dinzo::config::{BancosDoDia, Config};
use crate::dinzo::copias;
use crate::dinzo::limite::Limitador;
use crate::dinzo::motor::ACaminho;
use crate::dinzo::pessoas::PRINCIPAL;
use crate::global::GLOBAL;
use crate::historico::registrando;

pub const DINZO_RAPIDA: &str = "dinzo_rapida";
pub const DINZO_COMPLETA: &str = "dinzo_completa";
pub const CARTEIRA: &str = "carteira";
pub const RECORRENTES: &str = "recorrentes";
pub const BACKUP: &str = "backup";
/// O aviso do dia pelo ntfy (`avisos`), no espaço `global`: um por pessoa, não por espaço.
pub const AVISOS: &str = "avisos";

/// A rápida a cada 3 h; a carteira a partir das 6 h.
const HORAS_ENTRE_RAPIDAS: i64 = 3;
const HORA_DA_CARTEIRA: u32 = 6;
/// O backup do dia, de madrugada (com o dia anterior inteiro).
const HORA_DO_BACKUP: u32 = 3;
/// O aviso do dia, de manhã.
const HORA_DOS_AVISOS: u32 = 8;

/// O que já rodou, de cada trabalho em cada espaço: quando, e o mês da completa.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Feito {
    pub ultimo: Option<NaiveDateTime>,
    pub mes: Option<String>,
}

/// O que venceu em [agora], dado o que já rodou (`trabalhos` de um espaço). Atrasado roda uma vez só.
/// [devidos] no [espaco]: o `global` não tem lançamentos, só o backup.
pub fn devidos_em(espaco: &str, agora: NaiveDateTime, feitos: &HashMap<String, Feito>, com_dinzo: bool) -> Vec<&'static str> {
    let mut v = devidos(agora, feitos, com_dinzo);
    if espaco == GLOBAL {
        v.retain(|t| *t == BACKUP);
        let ultimo = feitos.get(AVISOS).and_then(|f| f.ultimo);
        if agora.hour() >= HORA_DOS_AVISOS && ultimo.is_none_or(|u| u.date() != agora.date()) {
            v.push(AVISOS);
        }
    }
    v
}

pub fn devidos(agora: NaiveDateTime, feitos: &HashMap<String, Feito>, com_dinzo: bool) -> Vec<&'static str> {
    let ultimo = |n: &str| feitos.get(n).and_then(|f| f.ultimo);
    let hoje = agora.date();
    let mut v = Vec::new();
    if ultimo(RECORRENTES).is_none_or(|u| u.date() != hoje) {
        v.push(RECORRENTES);
    }
    let backup = agora.hour() >= HORA_DO_BACKUP && ultimo(BACKUP).is_none_or(|u| u.date() != hoje);
    if !com_dinzo {
        if backup {
            v.push(BACKUP);
        }
        return v;
    }
    let mes = format!("{}-{:02}", hoje.year(), hoje.month());
    if feitos.get(DINZO_COMPLETA).and_then(|f| f.mes.as_deref()) != Some(mes.as_str()) {
        v.push(DINZO_COMPLETA);
    } else if ultimo(DINZO_RAPIDA).is_none_or(|u| agora - u >= chrono::Duration::hours(HORAS_ENTRE_RAPIDAS)) {
        v.push(DINZO_RAPIDA);
    }
    if agora.hour() >= HORA_DA_CARTEIRA && ultimo(CARTEIRA).is_none_or(|u| u.date() != hoje) {
        v.push(CARTEIRA);
    }
    if backup {
        v.push(BACKUP);
    }
    v
}

/// O estado dos trabalhos em `servidor.db`.
pub struct Trabalhos {
    con: Mutex<Connection>,
    /// Um trabalho por vez em cada espaço.
    vez: Mutex<HashMap<String, Arc<tokio::sync::Mutex<()>>>>,
    pub limite: Arc<Limitador>,
    /// O endereço da Dinzo (`AUPP_DINZO_URL` troca, nos testes).
    pub base: String,
}

impl Trabalhos {
    pub fn abrir(dados: &Path) -> anyhow::Result<Trabalhos> {
        let con = Connection::open(dados.join("servidor.db"))?;
        con.execute_batch(
            "CREATE TABLE IF NOT EXISTS trabalhos (nome TEXT NOT NULL, espaco TEXT NOT NULL, ultimo TEXT, mes TEXT, estado TEXT, texto TEXT, PRIMARY KEY (nome, espaco));
             CREATE TABLE IF NOT EXISTS estado_espaco (espaco TEXT NOT NULL, chave TEXT NOT NULL, valor TEXT, PRIMARY KEY (espaco, chave));
             CREATE TABLE IF NOT EXISTS dinzo_registro (id INTEGER PRIMARY KEY AUTOINCREMENT, espaco TEXT, em TEXT, gatilho TEXT, modo TEXT, resultado TEXT,
                 resumo TEXT, avisos TEXT, itens TEXT);",
        )?;
        Ok(Trabalhos {
            con: Mutex::new(con),
            vez: Mutex::new(HashMap::new()),
            limite: Arc::new(Limitador::default()),
            base: std::env::var("AUPP_DINZO_URL").unwrap_or_else(|_| crate::dinzo::api::BASE.into()),
        })
    }

    pub fn feitos(&self, espaco: &str) -> Result<HashMap<String, Feito>, Erro> {
        let con = self.con.lock();
        let mut st = con.prepare("SELECT nome, ultimo, mes FROM trabalhos WHERE espaco = ?1")?;
        let lista = st
            .query_map([espaco], |r| {
                let ultimo: Option<String> = r.get(1)?;
                Ok((
                    r.get::<_, String>(0)?,
                    Feito {
                        ultimo: ultimo.and_then(|u| NaiveDateTime::parse_from_str(&u, "%Y-%m-%dT%H:%M:%S").ok()),
                        mes: r.get(2)?,
                    },
                ))
            })?
            .collect::<rusqlite::Result<_>>()?;
        Ok(lista)
    }

    fn marcar(&self, nome: &str, espaco: &str, estado: &str, texto: &str, terminou: bool) -> Result<(), Erro> {
        let agora = Local::now().naive_local();
        let con = self.con.lock();
        con.execute("INSERT OR IGNORE INTO trabalhos (nome, espaco) VALUES (?1, ?2)", (nome, espaco))?;
        con.execute("UPDATE trabalhos SET estado = ?1, texto = ?2 WHERE nome = ?3 AND espaco = ?4", (estado, texto, nome, espaco))?;
        if terminou {
            let mes = format!("{}-{:02}", agora.year(), agora.month());
            con.execute(
                "UPDATE trabalhos SET ultimo = ?1, mes = ?2 WHERE nome = ?3 AND espaco = ?4",
                (agora.format("%Y-%m-%dT%H:%M:%S").to_string(), mes, nome, espaco),
            )?;
        }
        Ok(())
    }

    fn ler_estado(&self, espaco: &str, chave: &str) -> Option<String> {
        self.con
            .lock()
            .query_row("SELECT valor FROM estado_espaco WHERE espaco = ?1 AND chave = ?2", (espaco, chave), |r| r.get(0))
            .optional()
            .ok()
            .flatten()
            .flatten()
    }

    fn gravar_estado(&self, espaco: &str, chave: &str, valor: &str) -> Result<(), Erro> {
        self.con
            .lock()
            .execute("INSERT OR REPLACE INTO estado_espaco (espaco, chave, valor) VALUES (?1, ?2, ?3)", (espaco, chave, valor))?;
        Ok(())
    }

    fn registrar(&self, espaco: &str, gatilho: &str, modo: &str, resultado: &str, r: &aplicar::Resultado) -> Result<(), Erro> {
        self.con.lock().execute(
            "INSERT INTO dinzo_registro (espaco, em, gatilho, modo, resultado, resumo, avisos, itens) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            (
                espaco,
                Local::now().naive_local().format("%Y-%m-%dT%H:%M:%S").to_string(),
                gatilho,
                modo,
                resultado,
                r.resumo(),
                json!(r.avisos).to_string(),
                json!(r.itens).to_string(),
            ),
        )?;
        Ok(())
    }

    /// O registro das últimas sincronizações (`DinzoSyncLog`), da mais nova.
    pub fn registro(&self, espaco: &str, quantos: i64) -> Result<Value, Erro> {
        let con = self.con.lock();
        crate::metodos::util::linhas(
            &con,
            "SELECT em, gatilho, modo, resultado, resumo, avisos, itens FROM dinzo_registro WHERE espaco = ?1 ORDER BY id DESC LIMIT ?2",
            (espaco, quantos),
        )
    }

    fn vez_de(&self, espaco: &str) -> Arc<tokio::sync::Mutex<()>> {
        self.vez.lock().entry(espaco.to_string()).or_default().clone()
    }
}

/// A chave da Dinzo do servidor; sem ela, nada da Dinzo roda.
pub fn dinzo(estado: &Estado) -> Option<Dinzo> {
    crate::segredos::ler("dinzo.txt").map(|chave| Dinzo::nova(chave, estado.trabalhos.base.clone(), estado.trabalhos.limite.clone()))
}

fn preferencia(con: &Connection, chave: &str) -> Option<String> {
    con.query_row("SELECT value FROM space_prefs WHERE key = ?1", [chave], |r| r.get(0)).optional().ok().flatten().flatten()
}

/// O que a sincronização precisa saber antes: as escolhas do espaço (cada pessoa as suas) e quem é quem na Dinzo
/// (no `global`; sem ele, no espaço principal).
fn contexto(estado: &Estado, espaco: &str) -> Result<Contexto, Erro> {
    let espacos = estado.bancos.espacos();
    let geral = [GLOBAL, PRINCIPAL].into_iter().find(|g| espacos.iter().any(|e| e == g)).unwrap_or(espaco).to_string();
    let pessoas = estado.bancos.com(&geral, |con| Ok(preferencia(con, "pessoas")))?;
    let (config, bancos, produtos, totais) = estado.bancos.com(espaco, |con| {
        Ok((
            preferencia(con, "dinzoConfig"),
            preferencia(con, "dailyBanks"),
            preferencia(con, "dailyProducts"),
            preferencia(con, "totalWallets").and_then(|t| serde_json::from_str::<Vec<String>>(&t).ok()).unwrap_or_default(),
        ))
    })?;
    let enviados: Vec<ACaminho> = estado
        .trabalhos
        .ler_estado(espaco, "a_caminho")
        .and_then(|t| serde_json::from_str::<Vec<Value>>(&t).ok())
        .unwrap_or_default()
        .iter()
        .filter_map(|m| {
            Some(ACaminho {
                banco: m["bank"].as_str()?.into(),
                produto: m["product"].as_str()?.into(),
                desde: NaiveDate::parse_from_str(m["since"].as_str()?, "%Y-%m-%d").ok()?,
                valor: m["amount"].as_f64()?,
                pessoa: m["person"].as_str().map(str::to_string),
            })
        })
        .collect();
    Ok(Contexto {
        espaco: espaco.into(),
        config: Config::de_json(config.as_deref()),
        pessoas_json: pessoas,
        bancos: BancosDoDia::de_json(bancos.as_deref(), produtos.as_deref()),
        totais,
        ultima: estado.trabalhos.feitos(espaco)?.values().filter_map(|f| f.ultimo).max().map(|u| u.date()),
        enviados,
    })
}

const MUDA: [&str; 7] = [
    "records",
    "records_tags",
    "categories",
    "wallets",
    "space_prefs",
    "recurrent_record_patterns",
    "fork_tags",
];

fn avisar(estado: &Estado, espaco: &str, nome: &str, situacao: &str, texto: &str) {
    estado
        .avisos
        .enviar(espaco, json!({"ev": "trabalho", "s": espaco, "nome": nome, "estado": situacao, "texto": texto}).to_string());
}

/// Uma sincronização da Dinzo no [espaco]: o que não precisa de decisão entra; o resto vira pendência.
pub async fn sincronizar(estado: &Arc<Estado>, espaco: &str, completa: bool, gatilho: &str) -> Result<aplicar::Resultado, String> {
    let nome = if completa { DINZO_COMPLETA } else { DINZO_RAPIDA };
    let d = dinzo(estado).ok_or("Sem a chave da Dinzo no servidor")?;
    let vez = estado.trabalhos.vez_de(espaco);
    let _vez = vez.lock().await;
    avisar(estado, espaco, nome, "rodando", if completa { "Sync completo do mês com a Dinzo…" } else { "Sincronizando com a Dinzo…" });
    let resultado: Result<aplicar::Resultado, String> = async {
        let ctx = contexto(estado, espaco).map_err(|e| e.to_string())?;
        let mut p = aplicar::preparar(&d, &ctx, completa, true, |f| estado.bancos.com(espaco, |con| f(con)))
            .await
            .map_err(|e| e.to_string())?;
        // A carteira completa vem junto da completa; a rápida usa a guardada para as ordens da corretora.
        let investimentos = if p.completa {
            let (carteira, posicoes, _) = copias::carteira(&d, &ctx.bancos, ctx.pessoas_json.as_deref(), espaco).await.map_err(|e| e.to_string())?;
            estado.bancos.com(espaco, |con| copias::guardar(con, copias::CARTEIRA, &carteira)).map_err(|e| e.to_string())?;
            posicoes
        } else {
            estado.bancos.com(espaco, |con| copias::posicoes_guardadas(con)).map_err(|e| e.to_string())?
        };
        // O que a pessoa já decidiu entra como ela escolheu; do resto, o que precisa dela fica pendente.
        let decisoes = estado.bancos.com(espaco, |con| crate::pendencias::decisoes(con)).map_err(|e| e.to_string())?;
        let (decididos, resto, usadas) = crate::pendencias::com_decisoes(std::mem::take(&mut p.plano.itens), &decisoes);
        let resto = crate::dinzo::motor::Plano { itens: resto };
        let pendentes: Vec<_> = resto.itens.iter().filter(|i| i.precisa_revisao()).cloned().collect();
        p.plano = crate::dinzo::motor::Plano {
            itens: resto.sem_revisao().itens.into_iter().chain(decididos).collect(),
        };
        let hoje = Local::now().date_naive();
        let mut r = estado
            .bancos
            .com(espaco, |con| {
                let r = registrando(con, "Dinzo", |tx, reg| {
                    reg.sem_automatico();
                    aplicar::aplicar(
                        tx,
                        &ParaAplicar {
                            preparado: &p,
                            ctx: &ctx,
                            investimentos: &investimentos,
                            hoje,
                        },
                    )
                })?;
                let pessoas = crate::dinzo::pessoas::Pessoas::de(ctx.pessoas_json.as_deref(), &p.conexoes);
                copias::guardar(con, copias::CONEXOES, &copias::conexoes_json(&copias::conexoes_do_espaco(&p.conexoes, &pessoas, espaco)))?;
                crate::pendencias::guardar(con, &pendentes)?;
                crate::pendencias::esquecer(con, &usadas)?;
                Ok(r)
            })
            .map_err(|e| e.to_string())?;
        r.itens.extend(aplicar::arquivar_aportes(&d, &p).await);
        // Saldo de cada banco contra as transações: o que não bate vira aviso.
        let do_espaco = crate::dinzo::pessoas::DoEspaco { pessoas: &p.pessoas, principal: ctx.espaco.clone() };
        let contas: Vec<_> = p.contas.iter().filter(|c| do_espaco.inclui(Some(&c.id))).collect();
        let anterior = estado.trabalhos.ler_estado(espaco, crate::dinzo::conferencia::CHAVE);
        let agora = Local::now().format("%d/%m %H:%M").to_string();
        let conferencia = crate::dinzo::conferencia::conferir(anterior.as_deref(), &contas, &p.transacoes, p.de, hoje, &agora);
        estado
            .trabalhos
            .gravar_estado(espaco, crate::dinzo::conferencia::CHAVE, &conferencia.estado)
            .map_err(|e| e.to_string())?;
        r.itens.extend(conferencia.linhas);
        r.avisos.extend(conferencia.avisos);
        let a_caminho: Vec<Value> = p
            .a_caminho
            .iter()
            .map(|m| json!({"bank": m.banco, "product": m.produto, "since": m.desde.format("%Y-%m-%d").to_string(), "amount": m.valor, "person": m.pessoa}))
            .collect();
        estado.trabalhos.gravar_estado(espaco, "a_caminho", &Value::Array(a_caminho).to_string()).map_err(|e| e.to_string())?;
        if !pendentes.is_empty() {
            r.avisos.push(format!("{} esperando você decidir", pendentes.len()));
        }
        Ok(r)
    }
    .await;
    match &resultado {
        Ok(r) => {
            let _ = estado.trabalhos.marcar(nome, espaco, "feito", &r.resumo(), true);
            if completa {
                // A completa vale também como a rápida.
                let _ = estado.trabalhos.marcar(DINZO_RAPIDA, espaco, "feito", &r.resumo(), true);
            }
            let situacao = if r.avisos.is_empty() { "aplicado" } else { "avisos" };
            let _ = estado.trabalhos.registrar(espaco, gatilho, if completa { "completo" } else { "rápido" }, situacao, r);
            estado.avisos.avisar(espaco, &MUDA);
            avisar(estado, espaco, nome, "feito", &r.resumo());
        }
        Err(e) => {
            tracing::warn!("Sincronização da Dinzo em {espaco} falhou: {e}");
            let _ = estado.trabalhos.marcar(nome, espaco, "erro", e, false);
            let _ = estado.trabalhos.registrar(
                espaco,
                gatilho,
                if completa { "completo" } else { "rápido" },
                "erro",
                &aplicar::Resultado { avisos: vec![e.clone()], ..Default::default() },
            );
            avisar(estado, espaco, nome, "erro", e);
        }
    }
    resultado
}

/// A carteira do dia (`InvestmentsCache.refresh`) e o painel, e o dinheiro do dia em dia com ela.
pub async fn carteira(estado: &Arc<Estado>, espaco: &str) -> Result<(), String> {
    let d = dinzo(estado).ok_or("Sem a chave da Dinzo no servidor")?;
    let vez = estado.trabalhos.vez_de(espaco);
    let _vez = vez.lock().await;
    avisar(estado, espaco, CARTEIRA, "rodando", "Lendo as posições…");
    let r: Result<(), String> = async {
        let ctx = contexto(estado, espaco).map_err(|e| e.to_string())?;
        let (carteira, _, conexoes) = copias::carteira(&d, &ctx.bancos, ctx.pessoas_json.as_deref(), espaco).await.map_err(|e| e.to_string())?;
        let pessoas = crate::dinzo::pessoas::Pessoas::de(ctx.pessoas_json.as_deref(), &conexoes);
        let painel = copias::painel(&d, &pessoas, espaco).await.map_err(|e| e.to_string())?;
        estado
            .bancos
            .com(espaco, |con| {
                copias::guardar(con, copias::CARTEIRA, &carteira)?;
                let mut painel = painel.clone();
                copias::com_nomes(con, &mut painel)?;
                copias::guardar(con, copias::PAINEL, &painel)?;
                copias::guardar(con, copias::CONEXOES, &copias::conexoes_json(&copias::conexoes_do_espaco(&conexoes, &pessoas, espaco)))
            })
            .map_err(|e| e.to_string())
    }
    .await;
    match &r {
        Ok(()) => {
            let _ = estado.trabalhos.marcar(CARTEIRA, espaco, "feito", "Carteira atualizada", true);
            estado.avisos.avisar(espaco, &["space_prefs"]);
            avisar(estado, espaco, CARTEIRA, "feito", "Carteira atualizada");
        }
        Err(e) => {
            let _ = estado.trabalhos.marcar(CARTEIRA, espaco, "erro", e, false);
            avisar(estado, espaco, CARTEIRA, "erro", e);
        }
    }
    r
}

/// As recorrentes que venceram até o fim de hoje.
pub fn recorrentes(estado: &Arc<Estado>, espaco: &str) -> Result<usize, Erro> {
    let agora = Local::now();
    let fim = agora
        .date_naive()
        .and_hms_opt(23, 59, 59)
        .unwrap()
        .and_local_timezone(Local)
        .single()
        .map(|t| t.timestamp_millis())
        .unwrap_or_default();
    let ate = fim + 400 * 24 * 60 * 60 * 1000;
    let n = estado.bancos.com(espaco, |con| {
        registrando(con, "Recorrentes", |tx, reg| {
            reg.sem_automatico();
            crate::recorrentes_gerar::gravar_vencidas(tx, fim, ate)
        })
    })?;
    estado.trabalhos.marcar(RECORRENTES, espaco, "feito", &format!("{n} lançados"), true)?;
    if n > 0 {
        estado.avisos.avisar(espaco, &["records", "records_tags", "recurrent_record_patterns"]);
    }
    Ok(n)
}

/// O backup cifrado do dia no R2.
pub async fn backup(estado: &Arc<Estado>, espaco: &str) -> Result<(), String> {
    let r = crate::backup::enviar(estado, espaco).await;
    match &r {
        Ok(texto) => {
            let _ = estado.trabalhos.marcar(BACKUP, espaco, "feito", texto, true);
        }
        Err(e) => {
            let _ = estado.trabalhos.marcar(BACKUP, espaco, "erro", e, false);
        }
    }
    r.map(|_| ())
}

/// O aviso do dia de cada pessoa ([crate::avisos]).
pub async fn avisos(estado: &Arc<Estado>) -> Result<(), String> {
    let destinos = crate::avisos::destinos();
    let n = crate::avisos::enviar(estado, &destinos, Local::now().date_naive()).await?;
    estado.trabalhos.marcar(AVISOS, GLOBAL, "feito", &format!("{n} aviso(s)"), true).map_err(|e| e.to_string())
}

/// Uma volta do agendador: em cada espaço, o que venceu.
pub async fn volta(estado: &Arc<Estado>) {
    let com_dinzo = dinzo(estado).is_some();
    let agora = Local::now().naive_local();
    for espaco in estado.bancos.espacos() {
        let feitos = match estado.trabalhos.feitos(&espaco) {
            Ok(f) => f,
            Err(e) => {
                tracing::error!("Estado dos trabalhos de {espaco}: {e}");
                continue;
            }
        };
        for t in devidos_em(&espaco, agora, &feitos, com_dinzo) {
            let r = match t {
                RECORRENTES => recorrentes(estado, &espaco).map(|_| ()).map_err(|e| e.to_string()),
                DINZO_COMPLETA => sincronizar(estado, &espaco, true, "auto").await.map(|_| ()),
                DINZO_RAPIDA => sincronizar(estado, &espaco, false, "auto").await.map(|_| ()),
                BACKUP => backup(estado, &espaco).await,
                AVISOS => avisos(estado).await,
                _ => carteira(estado, &espaco).await,
            };
            if let Err(e) = r {
                tracing::warn!("Trabalho {t} em {espaco}: {e}");
            }
        }
    }
}

/// O agendador: uma volta por minuto, para sempre.
pub fn iniciar(estado: Arc<Estado>) {
    tokio::spawn(async move {
        let mut relogio = tokio::time::interval(std::time::Duration::from_secs(60));
        loop {
            relogio.tick().await;
            volta(&estado).await;
        }
    });
}

/// Os pedidos de trabalho do app: `trabalho.dinzo {modo}`, `trabalho.recorrentes`, `trabalho.carteira`, `trabalho.estado`, `trabalho.registro`.
pub async fn pedido(estado: &Arc<Estado>, espaco: &str, m: &str, a: &Value) -> Option<Result<Value, Erro>> {
    Some(match m {
        "trabalho.dinzo" => {
            let completa = a["modo"] == "completa";
            sincronizar(estado, espaco, completa, "manual").await.map(|r| json!({"resumo": r.resumo(), "avisos": r.avisos})).map_err(Erro::Argumento)
        }
        "trabalho.recorrentes" => recorrentes(estado, espaco).map(|n| json!(n)),
        "trabalho.carteira" => carteira(estado, espaco).await.map(|_| Value::Null).map_err(Erro::Argumento),
        "trabalho.estado" => estado.trabalhos.con.lock().prepare("SELECT nome, ultimo, estado, texto FROM trabalhos WHERE espaco = ?1").map_err(Erro::from).and_then(|mut st| {
            let lista: Vec<Value> = st
                .query_map([espaco], |r| Ok(json!({"nome": r.get::<_, String>(0)?, "ultimo": r.get::<_, Option<String>>(1)?, "estado": r.get::<_, Option<String>>(2)?, "texto": r.get::<_, Option<String>>(3)?})))?
                .collect::<rusqlite::Result<_>>()?;
            Ok(Value::Array(lista))
        }),
        "trabalho.registro" => estado.trabalhos.registro(espaco, a["quantos"].as_i64().unwrap_or(30)),
        _ => return None,
    })
}

#[cfg(test)]
mod testes {
    use super::*;

    fn em(a: i32, m: u32, d: u32, h: u32) -> NaiveDateTime {
        NaiveDate::from_ymd_opt(a, m, d).unwrap().and_hms_opt(h, 0, 0).unwrap()
    }

    fn feito(ultimo: NaiveDateTime) -> Feito {
        Feito {
            ultimo: Some(ultimo),
            mes: Some(format!("{}-{:02}", ultimo.year(), ultimo.month())),
        }
    }

    #[test]
    fn pc_volta_depois_de_dias_roda_cada_um_uma_vez() {
        let antes = em(2026, 12, 10, 9);
        let feitos: HashMap<String, Feito> = [RECORRENTES, DINZO_COMPLETA, DINZO_RAPIDA, CARTEIRA].iter().map(|n| (n.to_string(), feito(antes))).collect();
        assert_eq!(devidos(em(2026, 12, 16, 10), &feitos, true), [RECORRENTES, DINZO_RAPIDA, CARTEIRA, BACKUP]);
        // Sem a Dinzo, as recorrentes e o backup.
        assert_eq!(devidos(em(2026, 12, 16, 10), &feitos, false), [RECORRENTES, BACKUP]);
        // Antes das 3 h, o backup espera.
        assert_eq!(devidos(em(2026, 12, 16, 2), &feitos, false), [RECORRENTES]);
    }

    #[test]
    fn dia_primeiro_perdido_roda_a_completa() {
        let novembro = em(2026, 11, 28, 9);
        let feitos: HashMap<String, Feito> = [DINZO_COMPLETA, DINZO_RAPIDA].iter().map(|n| (n.to_string(), feito(novembro))).collect();
        let d = devidos(em(2026, 12, 3, 8), &feitos, true);
        assert!(d.contains(&DINZO_COMPLETA) && !d.contains(&DINZO_RAPIDA), "{d:?}");
    }

    #[test]
    fn no_global_so_o_backup() {
        let nada = HashMap::new();
        assert!(devidos(em(2026, 12, 16, 8), &nada, true).len() > 1);
        assert_eq!(devidos_em(GLOBAL, em(2026, 12, 16, 7), &nada, true), [BACKUP]);
        assert_eq!(devidos_em("eu", em(2026, 12, 16, 8), &nada, true), devidos(em(2026, 12, 16, 8), &nada, true));
    }

    #[test]
    fn aviso_do_dia_no_global_uma_vez_das_8_h() {
        let nada = HashMap::new();
        assert!(!devidos_em(GLOBAL, em(2026, 12, 16, 7), &nada, true).contains(&AVISOS));
        assert!(devidos_em(GLOBAL, em(2026, 12, 16, 8), &nada, true).contains(&AVISOS));
        assert!(!devidos_em("eu", em(2026, 12, 16, 9), &nada, true).contains(&AVISOS));
        let hoje: HashMap<String, Feito> = [(AVISOS.to_string(), feito(em(2026, 12, 16, 8)))].into();
        assert!(!devidos_em(GLOBAL, em(2026, 12, 16, 22), &hoje, true).contains(&AVISOS));
        // O PC desligado às 8 h: quando volta, no mesmo dia.
        let ontem: HashMap<String, Feito> = [(AVISOS.to_string(), feito(em(2026, 12, 15, 8)))].into();
        assert!(devidos_em(GLOBAL, em(2026, 12, 16, 23), &ontem, true).contains(&AVISOS));
    }

    #[test]
    fn rapida_so_depois_de_tres_horas_e_carteira_so_de_manha() {
        let feitos: HashMap<String, Feito> = [
            (RECORRENTES, em(2026, 12, 16, 0)),
            (DINZO_COMPLETA, em(2026, 12, 1, 3)),
            (DINZO_RAPIDA, em(2026, 12, 16, 4)),
            (BACKUP, em(2026, 12, 16, 3)),
        ]
        .iter()
        .map(|(n, t)| (n.to_string(), feito(*t)))
        .collect();
        assert!(devidos(em(2026, 12, 16, 5), &feitos, true).is_empty());
        assert_eq!(devidos(em(2026, 12, 16, 7), &feitos, true), [DINZO_RAPIDA, CARTEIRA]);
    }

    #[test]
    fn cada_espaco_sincroniza_com_as_proprias_escolhas_e_as_pessoas_do_global() {
        let dir = tempfile::tempdir().unwrap();
        for espaco in ["eu", "p-ana", GLOBAL] {
            crate::bancos::teste::banco_vazio(dir.path(), espaco);
        }
        std::fs::write(dir.path().join("usuarios.json"), "{}").unwrap();
        let estado = Estado::abrir(dir.path()).unwrap();
        let por = |espaco: &str, chave: &str, valor: &str| {
            estado
                .bancos
                .com(espaco, |c| Ok(c.execute("INSERT INTO space_prefs (key, value) VALUES (?1, ?2)", (chave, valor))?))
                .unwrap();
        };
        por("eu", "dailyBanks", r#"{"Nubank": false}"#);
        por("eu", "dinzoConfig", r#"{"selfIdentifiers": ["doc-do-eu"]}"#);
        por(GLOBAL, "pessoas", r#"{"pessoas": [{"id": "eu", "nome": "Eu"}, {"id": "p-ana", "nome": "Ana"}]}"#);
        por("p-ana", "dailyBanks", r#"{"Nubank": true, "C6": false}"#);
        let ana = contexto(&estado, "p-ana").unwrap();
        assert!(ana.bancos.do_dia("Nubank"));
        assert!(!ana.bancos.do_dia("C6"));
        assert!(ana.config.meus_documentos.is_empty());
        assert!(ana.pessoas_json.is_some_and(|p| p.contains("p-ana")));
        let eu = contexto(&estado, "eu").unwrap();
        assert!(!eu.bancos.do_dia("Nubank"));
        assert_eq!(eu.config.meus_documentos, ["doc-do-eu"]);
        assert!(eu.pessoas_json.is_some_and(|p| p.contains("p-ana")));
    }

    #[tokio::test]
    async fn duas_sincronizacoes_ao_mesmo_tempo_nao_gravam_em_dobro() {
        let dir = tempfile::tempdir().unwrap();
        let t = Trabalhos::abrir(dir.path()).unwrap();
        let (a, b) = (t.vez_de("eu"), t.vez_de("eu"));
        let primeira = a.lock().await;
        // A segunda espera a primeira acabar.
        assert!(b.try_lock().is_err());
        drop(primeira);
        assert!(b.try_lock().is_ok());
    }
}
