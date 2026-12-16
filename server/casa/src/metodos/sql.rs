//! SQL direto do app (`sql.consultar`, `sql.executar`, `sql.lote`): ponte para o código que ainda monta SQL fora da
//! camada de banco (Dinzo, dinheiro do dia, lotes de ativos…). Sai com a fase 3, quando essa lógica vem para cá.

use rusqlite::Connection;
use rusqlite::types::Value as Sql;
use serde_json::{Value, json};

use super::util::{arg, linhas, lista, sql};
use super::{Contexto, Resposta};
use crate::bancos::Erro;
use crate::historico::registrando;

/// As tabelas do esquema (as únicas que um "mudou" pode citar).
const TABELAS: [&str; 9] = [
    "records",
    "records_tags",
    "categories",
    "wallets",
    "recurrent_record_patterns",
    "space_prefs",
    "fork_tags",
    "change_log",
    "android_metadata",
];

/// As tabelas que [sql] grava: `INSERT [OR x] INTO t`, `REPLACE INTO t`, `UPDATE [OR x] t`, `DELETE FROM t`.
pub fn tabelas_gravadas(sql: &str) -> Vec<&'static str> {
    let palavras: Vec<String> = sql
        .split(|c: char| c.is_whitespace() || c == '(')
        .filter(|p| !p.is_empty())
        .map(|p| p.trim_matches(['"', '`']).to_lowercase())
        .collect();
    let mut i = 0;
    let alvo = match palavras.first().map(String::as_str) {
        Some("insert") | Some("replace") => {
            while i < palavras.len() && palavras[i] != "into" {
                i += 1;
            }
            palavras.get(i + 1)
        }
        Some("update") => palavras.get(if palavras.get(1).map(String::as_str) == Some("or") { 3 } else { 1 }),
        Some("delete") => palavras.get(2),
        _ => None,
    };
    alvo.and_then(|t| TABELAS.iter().find(|n| **n == t.as_str()).copied()).into_iter().collect()
}

fn args_de(a: &Value) -> Vec<Sql> {
    a["args"].as_array().map(|l| l.iter().map(sql).collect()).unwrap_or_default()
}

fn texto<'a>(a: &'a Value) -> Result<&'a str, Erro> {
    arg(a, "sql")?.as_str().ok_or_else(|| Erro::Argumento("sql: esperava texto".into()))
}

fn executar_um(con: &Connection, a: &Value) -> Result<Value, Erro> {
    let n = con.execute(texto(a)?, rusqlite::params_from_iter(args_de(a)))?;
    Ok(json!({"changes": n, "lastId": con.last_insert_rowid()}))
}

pub fn chamar(con: &mut Connection, m: &str, a: &Value, ctx: &Contexto) -> Option<Result<Resposta, Erro>> {
    Some(match m {
        "sql.consultar" => (|| {
            let st = con.prepare_cached(texto(a)?)?;
            if !st.readonly() {
                return Err(Erro::Argumento("sql.consultar só lê: use sql.executar".into()));
            }
            drop(st);
            linhas(con, texto(a)?, rusqlite::params_from_iter(args_de(a)))
        })()
        .map(Resposta::leitura),
        "sql.executar" => (|| {
            let mudou = tabelas_gravadas(texto(a)?);
            let valor = registrando(con, &ctx.aparelho, |tx, reg| {
                reg.sem_automatico();
                executar_um(tx, a)
            })?;
            Ok(Resposta { valor, mudou })
        })(),
        "sql.lote" => (|| {
            let ops = lista(a, "ops")?;
            let mut mudou: Vec<&'static str> = Vec::new();
            for op in ops {
                for t in tabelas_gravadas(texto(op)?) {
                    if !mudou.contains(&t) {
                        mudou.push(t);
                    }
                }
            }
            let valor = registrando(con, &ctx.aparelho, |tx, reg| {
                reg.sem_automatico();
                Ok(Value::Array(ops.iter().map(|op| executar_um(tx, op)).collect::<Result<_, _>>()?))
            })?;
            Ok(Resposta { valor, mudou })
        })(),
        _ => return None,
    })
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::metodos::Contexto;
    use crate::metodos::teste::{banco, contar, entradas, pedir};
    use serde_json::json;

    #[test]
    fn consultar_devolve_linhas() {
        let (_d, mut con) = banco();
        con.execute("INSERT INTO space_prefs (key, value) VALUES ('a', '1'), ('b', '2')", []).unwrap();
        let r = pedir(&mut con, "sql.consultar", json!({"sql": "SELECT key, value FROM space_prefs WHERE key > ? ORDER BY key", "args": ["a"]})).unwrap();
        assert_eq!(r, json!([{"key": "b", "value": "2"}]));
    }

    #[test]
    fn consultar_recusa_escrita() {
        let (_d, mut con) = banco();
        con.execute("INSERT INTO space_prefs (key, value) VALUES ('a', '1')", []).unwrap();
        let e = pedir(&mut con, "sql.consultar", json!({"sql": "DELETE FROM space_prefs", "args": []})).unwrap_err();
        assert_eq!(e.codigo(), "argumento");
        assert_eq!(contar(&con, "space_prefs"), 1);
    }

    #[test]
    fn executar_grava_e_diz_a_tabela() {
        let (_d, mut con) = banco();
        let r = chamar(&mut con, "sql.executar", &json!({"sql": "INSERT INTO fork_tags (name) VALUES (?)", "args": ["x"]}), &Contexto { aparelho: "T".into() })
            .unwrap()
            .unwrap();
        assert_eq!(r.valor, json!({"changes": 1, "lastId": 1}));
        assert_eq!(r.mudou, vec!["fork_tags"]);
        assert!(entradas(&con).is_empty());
    }

    #[test]
    fn lote_e_atomico() {
        let (_d, mut con) = banco();
        let ops = json!({"ops": [{"sql": "INSERT INTO fork_tags (name) VALUES (?)", "args": ["x"]}, {"sql": "INSERT INTO tabela_que_nao_existe VALUES (1)", "args": []}]});
        assert!(pedir(&mut con, "sql.lote", ops).is_err());
        assert_eq!(contar(&con, "fork_tags"), 0);
        let ok = json!({"ops": [{"sql": "INSERT INTO fork_tags (name) VALUES (?)", "args": ["x"]}, {"sql": "UPDATE fork_tags SET name = ? WHERE name = ?", "args": ["y", "x"]}]});
        assert_eq!(pedir(&mut con, "sql.lote", ok).unwrap(), json!([{"changes": 1, "lastId": 1}, {"changes": 1, "lastId": 1}]));
    }

    #[test]
    fn tabelas_gravadas_reconhece_as_formas() {
        assert_eq!(tabelas_gravadas("insert or ignore into records_tags (a) values (1)"), vec!["records_tags"]);
        assert_eq!(tabelas_gravadas("REPLACE INTO space_prefs VALUES (1, 2)"), vec!["space_prefs"]);
        assert_eq!(tabelas_gravadas("UPDATE OR REPLACE \"wallets\" SET x = 1"), vec!["wallets"]);
        assert_eq!(tabelas_gravadas("  DELETE FROM records WHERE id IN (SELECT 1)"), vec!["records"]);
        assert_eq!(tabelas_gravadas("CREATE TABLE x (a)"), Vec::<&str>::new());
    }
}
