//! Os pedidos que o app faz: cada um tem o nome do método do Dart que ele substitui.

use rusqlite::Connection;
use serde_json::Value;

use crate::bancos::Erro;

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

pub fn chamar(con: &mut Connection, m: &str, a: &Value, _ctx: &Contexto) -> Result<Resposta, Erro> {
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
