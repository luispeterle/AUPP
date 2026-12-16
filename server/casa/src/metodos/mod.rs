//! Os pedidos que o app faz: cada um tem o nome do método do Dart que ele substitui.

use rusqlite::Connection;
use serde_json::Value;

use crate::bancos::Erro;

pub mod carteiras;
pub mod categorias;
pub mod lancamentos;
pub mod recorrentes;
pub mod sql;
pub mod tags;
pub mod util;

/// Quem pediu: o nome do aparelho, para o Histórico.
pub struct Contexto {
    pub aparelho: String,
}

impl Contexto {
    pub fn de(a: &Value) -> Contexto {
        Contexto {
            aparelho: a["_aparelho"].as_str().unwrap_or("?").to_string(),
        }
    }
}

/// O que volta e as tabelas que a gravação mexeu (vazio numa leitura).
pub struct Resposta {
    pub valor: Value,
    pub mudou: Vec<&'static str>,
}

impl Resposta {
    pub fn leitura(valor: Value) -> Resposta {
        Resposta { valor, mudou: Vec::new() }
    }
}

pub fn chamar(con: &mut Connection, m: &str, a: &Value, ctx: &Contexto) -> Result<Resposta, Erro> {
    if let Some(r) = carteiras::chamar(con, m, a, ctx) {
        return r;
    }
    if let Some(r) = categorias::chamar(con, m, a, ctx) {
        return r;
    }
    if let Some(r) = lancamentos::chamar(con, m, a, ctx) {
        return r;
    }
    if let Some(r) = tags::chamar(con, m, a, ctx) {
        return r;
    }
    if let Some(r) = recorrentes::chamar(con, m, a, ctx) {
        return r;
    }
    if let Some(r) = sql::chamar(con, m, a, ctx) {
        return r;
    }
    match m {
        "ping" => Ok(Resposta::leitura("pong".into())),
        #[cfg(test)]
        "teste.gravar" => {
            con.execute("INSERT INTO space_prefs (key, value) VALUES (?1, ?2)", [a["key"].as_str(), a["value"].as_str()])?;
            Ok(Resposta { valor: Value::Null, mudou: vec!["space_prefs"] })
        }
        #[cfg(test)]
        "teste.grande" => Ok(Resposta::leitura("x".repeat(20 * 1024).into())),
        _ => {
            let _ = (con, a);
            Err(Erro::Argumento(format!("método desconhecido: {m}")))
        }
    }
}

#[cfg(test)]
pub mod teste {
    use super::*;
    use crate::bancos::teste::banco_vazio;

    pub fn banco() -> (tempfile::TempDir, Connection) {
        let dir = tempfile::tempdir().unwrap();
        let p = banco_vazio(dir.path(), "eu");
        (dir, Connection::open(p).unwrap())
    }

    /// Um pedido como o app faria, do aparelho "Teste".
    pub fn pedir(con: &mut Connection, m: &str, a: Value) -> Result<Value, Erro> {
        chamar(con, m, &a, &Contexto { aparelho: "Teste".into() }).map(|r| r.valor)
    }

    pub fn contar(con: &Connection, tabela: &str) -> i64 {
        con.query_row(&format!("SELECT count(*) FROM {tabela}"), [], |r| r.get(0)).unwrap()
    }

    /// (ação, alvo, título) de cada entrada do Histórico.
    pub fn entradas(con: &Connection) -> Vec<(String, String, String)> {
        let mut st = con.prepare("SELECT action, target, title FROM change_log ORDER BY id").unwrap();
        st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).unwrap().map(Result::unwrap).collect()
    }
}
