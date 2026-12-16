//! Categorias: `getAllCategories`… `resetCategoryOrderIndexes`, como em `SqliteDatabase`.

use rusqlite::Connection;
use rusqlite::types::Value as Sql;
use serde_json::{Map, Value, json};

use super::util::{arg, atualizar, inserir, inteiro, linha, linhas, lista, objeto};
use super::{Contexto, Resposta};
use crate::bancos::Erro;
use crate::historico::registrando;

const MUDA: [&str; 1] = ["categories"];

/// Garante a categoria (`SqliteDatabase.ensureCategory`): só existe quando usada.
pub fn garantir(con: &Connection, c: &Map<String, Value>) -> Result<(), Erro> {
    let existe = linha(
        con,
        "SELECT 1 AS x FROM categories WHERE name = ?1 AND category_type = ?2 LIMIT 1",
        (texto(c, "name"), c.get("category_type").and_then(Value::as_i64)),
    )?;
    if existe.is_null() {
        inserir(con, "categories", c, "")?;
    }
    Ok(())
}

fn texto(m: &Map<String, Value>, k: &str) -> Option<String> {
    m.get(k).and_then(Value::as_str).map(str::to_string)
}

pub fn chamar(con: &mut Connection, m: &str, a: &Value, ctx: &Contexto) -> Option<Result<Resposta, Erro>> {
    Some(match m {
        "getAllCategories" => linhas(con, "SELECT * FROM categories", []).map(Resposta::leitura),
        "getCategoriesByType" => (|| linhas(con, "SELECT * FROM categories WHERE category_type = ?1", [inteiro(a, "categoryType")?]))().map(Resposta::leitura),
        "getCategory" => {
            (|| linha(con, "SELECT * FROM categories WHERE name = ?1 AND category_type = ?2", (arg(a, "categoryName")?.as_str(), inteiro(a, "categoryType")?)))(
            )
            .map(Resposta::leitura)
        }
        "addCategory" => (|| {
            let c = objeto(a, "category")?;
            let id = registrando(con, &ctx.aparelho, |tx, _| {
                let ja = linha(
                    tx,
                    "SELECT 1 AS x FROM categories WHERE name = ?1 AND category_type = ?2",
                    (texto(c, "name"), c.get("category_type").and_then(Value::as_i64)),
                )?;
                if !ja.is_null() {
                    return Err(Erro::JaExiste(format!("categoria {}", texto(c, "name").unwrap_or_default())));
                }
                inserir(tx, "categories", c, "")
            })?;
            Ok(Resposta { valor: id.into(), mudou: MUDA.to_vec() })
        })(),
        "ensureCategory" => (|| {
            let c = objeto(a, "category")?;
            registrando(con, &ctx.aparelho, |tx, _| garantir(tx, c))?;
            Ok(Resposta { valor: Value::Null, mudou: MUDA.to_vec() })
        })(),
        "updateCategory" => (|| {
            let (nome, tipo, nova) = (arg(a, "existingCategoryName")?.as_str(), inteiro(a, "existingCategoryType")?, objeto(a, "updatedCategory")?);
            let n = registrando(con, &ctx.aparelho, |tx, reg| {
                reg.ignorar("records");
                reg.ignorar("recurrent_record_patterns");
                let onde = [Sql::from(nome.map(str::to_string)), Sql::Integer(tipo)];
                let n = atualizar(tx, "categories", nova, "name = ? AND category_type = ?", &onde)?;
                let novo_nome: Map<String, Value> = [("category_name".to_string(), nova.get("name").cloned().unwrap_or(Value::Null))].into_iter().collect();
                atualizar(tx, "records", &novo_nome, "category_name = ? AND category_type = ?", &onde)?;
                atualizar(tx, "recurrent_record_patterns", &novo_nome, "category_name = ? AND category_type = ?", &onde)?;
                Ok(n)
            })?;
            Ok(Resposta {
                valor: json!(n),
                mudou: vec!["categories", "records", "recurrent_record_patterns"],
            })
        })(),
        "deleteCategory" => (|| {
            let (nome, tipo) = (arg(a, "name")?.as_str(), inteiro(a, "categoryType")?);
            registrando(con, &ctx.aparelho, |tx, reg| {
                reg.ignorar("recurrent_record_patterns");
                tx.execute("DELETE FROM categories WHERE name = ?1 AND category_type = ?2", (nome, tipo))?;
                tx.execute("DELETE FROM records WHERE category_name = ?1 AND category_type = ?2", (nome, tipo))?;
                tx.execute("DELETE FROM recurrent_record_patterns WHERE category_name = ?1 AND category_type = ?2", (nome, tipo))?;
                Ok(())
            })?;
            Ok(Resposta {
                valor: Value::Null,
                mudou: vec!["categories", "records", "records_tags", "recurrent_record_patterns"],
            })
        })(),
        "archiveCategory" => (|| {
            let (nome, tipo, arquivada) = (arg(a, "categoryName")?.as_str(), inteiro(a, "categoryType")?, arg(a, "isArchived")?.as_bool().unwrap_or(false));
            registrando(con, &ctx.aparelho, |tx, _| {
                tx.execute("UPDATE categories SET is_archived = ?1 WHERE name = ?2 AND category_type = ?3", (arquivada as i64, nome, tipo))?;
                Ok(())
            })?;
            Ok(Resposta { valor: Value::Null, mudou: MUDA.to_vec() })
        })(),
        "resetCategoryOrderIndexes" => (|| {
            let ordem = lista(a, "orderedCategories")?;
            registrando(con, &ctx.aparelho, |tx, reg| {
                reg.sem_automatico();
                for (i, c) in ordem.iter().enumerate() {
                    tx.execute(
                        "UPDATE categories SET sort_order = ?1 WHERE name = ?2 AND category_type = ?3",
                        (i as i64, c["name"].as_str(), c["category_type"].as_i64()),
                    )?;
                }
                Ok(())
            })?;
            Ok(Resposta { valor: Value::Null, mudou: MUDA.to_vec() })
        })(),
        _ => return None,
    })
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::metodos::teste::{banco, contar, entradas, pedir};
    use serde_json::json;

    fn mercado() -> Value {
        json!({"name": "Mercado", "category_type": 0, "last_used": null, "record_count": 0, "color": null, "is_archived": 0, "icon_emoji": "🛒", "sort_order": 0, "parent_name": null, "icon": 1234})
    }

    #[test]
    fn add_category_cria_e_recusa_repetida() {
        let (_d, mut con) = banco();
        pedir(&mut con, "addCategory", json!({"category": mercado()})).unwrap();
        assert_eq!(contar(&con, "categories"), 1);
        let e = pedir(&mut con, "addCategory", json!({"category": mercado()})).unwrap_err();
        assert_eq!(e.codigo(), "ja_existe");
        assert_eq!(entradas(&con), vec![("Criou".to_string(), "categories".to_string(), "Mercado".to_string())]);
    }

    #[test]
    fn update_category_renomeia_nos_lancamentos_e_so_registra_a_categoria() {
        let (_d, mut con) = banco();
        pedir(&mut con, "addCategory", json!({"category": mercado()})).unwrap();
        con.execute("INSERT INTO records (datetime, value, title, category_name, category_type) VALUES (1, -5.0, 'Pão', 'Mercado', 0)", [])
            .unwrap();
        con.execute("INSERT INTO recurrent_record_patterns (id, datetime, value, title, category_name, category_type, recurrent_period) VALUES ('r1', 1, -5.0, 'Pão', 'Mercado', 0, 1)", []).unwrap();
        let mut nova = mercado();
        nova["name"] = "Feira".into();
        let r = pedir(&mut con, "updateCategory", json!({"existingCategoryName": "Mercado", "existingCategoryType": 0, "updatedCategory": nova})).unwrap();
        assert_eq!(r, json!(1));
        let n: i64 = con.query_row("SELECT count(*) FROM records WHERE category_name = 'Feira'", [], |r| r.get(0)).unwrap();
        let p: i64 = con.query_row("SELECT count(*) FROM recurrent_record_patterns WHERE category_name = 'Feira'", [], |r| r.get(0)).unwrap();
        assert_eq!((n, p), (1, 1));
        assert_eq!(entradas(&con).last().unwrap(), &("Editou".to_string(), "categories".to_string(), "Feira".to_string()));
        assert_eq!(entradas(&con).len(), 2);
    }

    #[test]
    fn delete_category_apaga_lancamentos_e_recorrentes() {
        let (_d, mut con) = banco();
        pedir(&mut con, "addCategory", json!({"category": mercado()})).unwrap();
        con.execute("INSERT INTO records (datetime, value, title, category_name, category_type) VALUES (1, -5.0, 'Pão', 'Mercado', 0)", [])
            .unwrap();
        con.execute("INSERT INTO recurrent_record_patterns (id, datetime, value, title, category_name, category_type, recurrent_period) VALUES ('r1', 1, -5.0, 'Pão', 'Mercado', 0, 1)", []).unwrap();
        pedir(&mut con, "deleteCategory", json!({"name": "Mercado", "categoryType": 0})).unwrap();
        assert_eq!((contar(&con, "categories"), contar(&con, "records"), contar(&con, "recurrent_record_patterns")), (0, 0, 0));
        let alvos: Vec<String> = entradas(&con).into_iter().skip(1).map(|e| e.1).collect();
        assert_eq!(alvos, vec!["categories", "records"]);
    }

    #[test]
    fn archive_e_reordenar() {
        let (_d, mut con) = banco();
        pedir(&mut con, "addCategory", json!({"category": mercado()})).unwrap();
        let mut b = mercado();
        b["name"] = "Bar".into();
        pedir(&mut con, "addCategory", json!({"category": b})).unwrap();
        pedir(&mut con, "archiveCategory", json!({"categoryName": "Mercado", "categoryType": 0, "isArchived": true})).unwrap();
        pedir(
            &mut con,
            "resetCategoryOrderIndexes",
            json!({"orderedCategories": [{"name": "Bar", "category_type": 0}, {"name": "Mercado", "category_type": 0}]}),
        )
        .unwrap();
        let (arq, ordem): (i64, i64) = con
            .query_row("SELECT is_archived, sort_order FROM categories WHERE name = 'Mercado'", [], |r| Ok((r.get(0)?, r.get(1)?)))
            .unwrap();
        assert_eq!((arq, ordem), (1, 1));
        // Reordenar não entra no Histórico.
        assert_eq!(entradas(&con).len(), 3);
    }

    #[test]
    fn ensure_category_cria_uma_vez() {
        let (_d, mut con) = banco();
        pedir(&mut con, "ensureCategory", json!({"category": mercado()})).unwrap();
        pedir(&mut con, "ensureCategory", json!({"category": mercado()})).unwrap();
        assert_eq!(contar(&con, "categories"), 1);
    }

    #[test]
    fn leituras_devolvem_as_linhas() {
        let (_d, mut con) = banco();
        pedir(&mut con, "addCategory", json!({"category": mercado()})).unwrap();
        let todas = pedir(&mut con, "getAllCategories", json!({})).unwrap();
        assert_eq!(todas[0]["icon_emoji"], "🛒");
        assert_eq!(pedir(&mut con, "getCategoriesByType", json!({"categoryType": 1})).unwrap(), json!([]));
        assert_eq!(pedir(&mut con, "getCategory", json!({"categoryName": "Mercado", "categoryType": 0})).unwrap()["icon"], 1234);
        assert_eq!(pedir(&mut con, "getCategory", json!({"categoryName": "Nada", "categoryType": 0})).unwrap(), Value::Null);
    }
}
