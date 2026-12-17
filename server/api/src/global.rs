//! O espaço `global`: o que é de todos da família, num banco só dele. Ficam lá a família (`familia:*`) e quem é
//! quem na Dinzo (`pessoas`). Existe quando alguém em `usuarios.json` tem o escopo `global`. Não tem lançamentos:
//! o agendador só faz o backup dele.

use std::path::Path;

use rusqlite::{Connection, OptionalExtension};
use serde_json::{Map, Value};

use crate::bancos::{Bancos, ESQUEMA, Erro, VERSAO};
use crate::dinzo::pessoas::PRINCIPAL;

pub const GLOBAL: &str = "global";

/// As chaves que moram no `global`, vindas de onde moravam antes.
const DA_FAMILIA: &str = "familia:%";
const PESSOAS: &str = "pessoas";

fn alguem_tem(usuarios: &Map<String, Value>) -> bool {
    usuarios.values().any(|u| u["scopes"].as_array().is_some_and(|l| l.iter().any(|s| s == GLOBAL)))
}

/// Cria o banco do `global` (antes de abrir os bancos) quando alguém tem o escopo e ele ainda não existe.
pub fn preparar(dados: &Path, usuarios: &Map<String, Value>) -> anyhow::Result<()> {
    let caminho = dados.join("bancos").join(format!("{GLOBAL}.db"));
    if !alguem_tem(usuarios) || caminho.exists() {
        return Ok(());
    }
    std::fs::create_dir_all(dados.join("bancos"))?;
    let temporario = caminho.with_extension("db.novo");
    let _ = std::fs::remove_file(&temporario);
    let con = Connection::open(&temporario)?;
    con.execute_batch(ESQUEMA)?;
    con.pragma_update(None, "user_version", VERSAO)?;
    drop(con);
    std::fs::rename(&temporario, &caminho)?;
    tracing::info!("Espaço {GLOBAL} criado");
    Ok(())
}

/// Traz para o `global` a família (do espaço que a tem) e as pessoas (do principal), uma vez: o que o `global` já
/// tem fica.
pub fn mover(bancos: &Bancos) -> Result<(), Erro> {
    let espacos = bancos.espacos();
    if !espacos.iter().any(|e| e == GLOBAL) {
        return Ok(());
    }
    for espaco in espacos.iter().filter(|e| *e != GLOBAL) {
        let linhas = bancos.com(espaco, |con| {
            let mut v = linhas(con, "key LIKE ?1", DA_FAMILIA)?;
            if espaco == PRINCIPAL {
                v.extend(linhas(con, "key = ?1", PESSOAS)?);
            }
            Ok(v)
        })?;
        if linhas.is_empty() {
            continue;
        }
        let levadas: Vec<String> = bancos.com(GLOBAL, |con| {
            let tx = con.transaction()?;
            let mut levadas = Vec::new();
            for (chave, valor) in &linhas {
                let tem = tx.query_row("SELECT 1 FROM space_prefs WHERE key = ?1", [chave], |_| Ok(())).optional()?.is_some();
                if !tem {
                    tx.execute("INSERT INTO space_prefs (key, value) VALUES (?1, ?2)", (chave, valor))?;
                    levadas.push(chave.clone());
                }
            }
            tx.commit()?;
            Ok(levadas)
        })?;
        bancos.com(espaco, |con| {
            let tx = con.transaction()?;
            for chave in &levadas {
                tx.execute("DELETE FROM space_prefs WHERE key = ?1", [chave])?;
            }
            tx.commit()?;
            Ok(())
        })?;
        if !levadas.is_empty() {
            tracing::info!("{} chaves de {espaco} foram para o {GLOBAL}", levadas.len());
        }
    }
    Ok(())
}

fn linhas(con: &Connection, filtro: &str, valor: &str) -> Result<Vec<(String, Option<String>)>, Erro> {
    let mut st = con.prepare(&format!("SELECT key, value FROM space_prefs WHERE {filtro}"))?;
    let v = st.query_map([valor], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<Result<_, _>>()?;
    Ok(v)
}

#[cfg(test)]
mod testes {
    use super::*;
    use serde_json::json;

    fn usuarios(v: Value) -> Map<String, Value> {
        v.as_object().unwrap().clone()
    }

    fn valor(b: &Bancos, espaco: &str, chave: &str) -> Option<String> {
        b.com(espaco, |c| Ok(c.query_row("SELECT value FROM space_prefs WHERE key = ?1", [chave], |r| r.get(0)).optional()?))
            .unwrap()
    }

    fn por(b: &Bancos, espaco: &str, chave: &str, v: &str) {
        b.com(espaco, |c| Ok(c.execute("INSERT OR REPLACE INTO space_prefs (key, value) VALUES (?1, ?2)", (chave, v))?))
            .unwrap();
    }

    #[test]
    fn so_cria_quando_alguem_tem_o_escopo() {
        let dir = tempfile::tempdir().unwrap();
        preparar(dir.path(), &usuarios(json!({"ana": {"scopes": ["eu"]}}))).unwrap();
        assert!(!dir.path().join("bancos/global.db").exists());
        preparar(dir.path(), &usuarios(json!({"ana": {"scopes": ["eu", "global"]}}))).unwrap();
        let b = Bancos::abrir(dir.path()).unwrap();
        assert_eq!(b.espacos(), [GLOBAL]);
    }

    #[test]
    fn familia_e_pessoas_vao_para_o_global_uma_vez() {
        let dir = tempfile::tempdir().unwrap();
        crate::bancos::teste::banco_vazio(dir.path(), "eu");
        crate::bancos::teste::banco_vazio(dir.path(), "p-ana");
        preparar(dir.path(), &usuarios(json!({"ana": {"scopes": ["p-ana", "global"]}}))).unwrap();
        let b = Bancos::abrir(dir.path()).unwrap();
        por(&b, "p-ana", "familia:compras", "[1]");
        por(&b, "p-ana", "familia:humor", "[2]");
        por(&b, "p-ana", "budgetPlan", "{}");
        por(&b, "eu", "pessoas", "{\"pessoas\": []}");
        por(&b, "eu", "dinzoConfig", "{}");
        mover(&b).unwrap();
        assert_eq!(valor(&b, GLOBAL, "familia:compras").as_deref(), Some("[1]"));
        assert_eq!(valor(&b, GLOBAL, "familia:humor").as_deref(), Some("[2]"));
        assert_eq!(valor(&b, GLOBAL, "pessoas").as_deref(), Some("{\"pessoas\": []}"));
        assert_eq!(valor(&b, "p-ana", "familia:compras"), None);
        assert_eq!(valor(&b, "eu", "pessoas"), None);
        // O que é de cada espaço fica.
        assert_eq!(valor(&b, "p-ana", "budgetPlan").as_deref(), Some("{}"));
        assert_eq!(valor(&b, "eu", "dinzoConfig").as_deref(), Some("{}"));
        // De novo, com algo velho reaparecendo: o do global fica.
        por(&b, "p-ana", "familia:compras", "[9]");
        por(&b, GLOBAL, "familia:compras", "[3]");
        mover(&b).unwrap();
        assert_eq!(valor(&b, GLOBAL, "familia:compras").as_deref(), Some("[3]"));
        assert_eq!(valor(&b, "p-ana", "familia:compras").as_deref(), Some("[9]"));
    }
}
