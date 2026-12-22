//! Etiquetas: `getTagsForRecord`… `deleteTag`, os métodos de `ApiDatabase`.

use rusqlite::Connection;
use serde_json::{Value, json};

use super::util::{arg, inteiro, linhas, lista};
use super::{Contexto, Resposta};
use crate::bancos::Erro;
use crate::historico::registrando;

const MUDA: [&str; 2] = ["records_tags", "fork_tags"];

/// A primeira coluna de cada linha, como texto.
fn textos(con: &Connection, sql: &str, p: impl rusqlite::Params) -> Result<Value, Erro> {
    let mut st = con.prepare_cached(sql)?;
    let lista: Vec<String> = st.query_map(p, |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
    Ok(json!(lista))
}

fn texto<'a>(a: &'a Value, k: &str) -> Result<&'a str, Erro> {
    arg(a, k)?.as_str().ok_or_else(|| Erro::Argumento(format!("{k}: esperava texto")))
}

pub fn chamar(con: &mut Connection, m: &str, a: &Value, ctx: &Contexto) -> Option<Result<Resposta, Erro>> {
    Some(match m {
        "getTagsForRecord" => (|| textos(con, "SELECT tag_name FROM records_tags WHERE record_id = ?1", [inteiro(a, "recordId")?]))().map(Resposta::leitura),
        // Mais as etiquetas criadas antes de algum lançamento usar.
        "getAllTags" => textos(con, "SELECT DISTINCT tag_name FROM records_tags UNION SELECT name FROM fork_tags", []).map(Resposta::leitura),
        "getRecentlyUsedTags" => textos(
            con,
            "SELECT DISTINCT rt.tag_name FROM records_tags AS rt INNER JOIN records AS r ON rt.record_id = r.id ORDER BY r.datetime DESC LIMIT 10",
            [],
        )
        .map(Resposta::leitura),
        "getAllRecordTagAssociations" => linhas(con, "SELECT * FROM records_tags", []).map(Resposta::leitura),
        "getMostUsedTagsForCategory" => (|| {
            textos(
                con,
                "SELECT rt.tag_name, COUNT(rt.tag_name) as tag_count FROM records_tags AS rt INNER JOIN records AS r ON rt.record_id = r.id \
                 WHERE r.category_name = ?1 AND r.category_type = ?2 GROUP BY rt.tag_name ORDER BY tag_count DESC LIMIT 5",
                (texto(a, "categoryName")?, inteiro(a, "categoryType")?),
            )
        })()
        .map(Resposta::leitura),
        "addStandaloneTags" => (|| {
            let tags = lista(a, "tags")?;
            registrando(con, &ctx.aparelho, |tx, reg| {
                reg.sem_automatico();
                for t in tags.iter().filter_map(Value::as_str).map(str::trim).filter(|t| !t.is_empty()) {
                    tx.execute("INSERT OR IGNORE INTO fork_tags (name) VALUES (?1)", [t])?;
                }
                Ok(())
            })?;
            Ok(Resposta { valor: Value::Null, mudou: vec!["fork_tags"] })
        })(),
        "renameTag" => (|| {
            let (velha, nova) = (texto(a, "old")?, texto(a, "newTag")?);
            registrando(con, &ctx.aparelho, |tx, reg| {
                reg.sem_automatico();
                reg.anotar("Editou", "tags", &format!("{velha} → {nova}"));
                let ids: Vec<i64> = {
                    let mut st = tx.prepare("SELECT record_id FROM records_tags WHERE tag_name = ?1")?;
                    st.query_map([velha], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?
                };
                tx.execute("DELETE FROM records_tags WHERE tag_name = ?1", [velha])?;
                // A etiqueta avulsa acompanha.
                if tx.execute("DELETE FROM fork_tags WHERE name = ?1", [velha])? > 0 {
                    tx.execute("INSERT OR IGNORE INTO fork_tags (name) VALUES (?1)", [nova])?;
                }
                for id in ids {
                    tx.execute("INSERT OR REPLACE INTO records_tags (record_id, tag_name) VALUES (?1, ?2)", (id, nova))?;
                }
                Ok(())
            })?;
            Ok(Resposta { valor: Value::Null, mudou: MUDA.to_vec() })
        })(),
        "deleteTag" => (|| {
            let tag = texto(a, "tagToDelete")?;
            registrando(con, &ctx.aparelho, |tx, reg| {
                reg.sem_automatico();
                reg.anotar("Excluiu", "tags", tag);
                tx.execute("DELETE FROM records_tags WHERE tag_name = ?1", [tag])?;
                tx.execute("DELETE FROM fork_tags WHERE name = ?1", [tag])?;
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

    fn com_tags(con: &Connection) {
        con.execute_batch(
            "INSERT INTO records (id, datetime, value, title, category_name, category_type) VALUES (1, 100, -1.0, 'A', 'Mercado', 0), (2, 200, -2.0, 'B', 'Mercado', 0), (3, 300, -3.0, 'C', 'Bar', 0);
             INSERT INTO records_tags (record_id, tag_name) VALUES (1, 'casa'), (2, 'casa'), (2, 'viagem'), (3, 'festa');
             INSERT INTO fork_tags (name) VALUES ('banco'), ('casa');",
        )
        .unwrap();
    }

    #[test]
    fn leituras() {
        let (_d, mut con) = banco();
        com_tags(&con);
        assert_eq!(pedir(&mut con, "getTagsForRecord", json!({"recordId": 2})).unwrap(), json!(["casa", "viagem"]));
        let mut todas: Vec<String> = serde_json::from_value(pedir(&mut con, "getAllTags", json!({})).unwrap()).unwrap();
        todas.sort();
        assert_eq!(todas, vec!["banco", "casa", "festa", "viagem"]);
        assert_eq!(pedir(&mut con, "getRecentlyUsedTags", json!({})).unwrap()[0], "festa");
        assert_eq!(pedir(&mut con, "getMostUsedTagsForCategory", json!({"categoryName": "Mercado", "categoryType": 0})).unwrap()[0], "casa");
        assert_eq!(pedir(&mut con, "getAllRecordTagAssociations", json!({})).unwrap().as_array().unwrap().len(), 4);
    }

    #[test]
    fn renomear_leva_a_avulsa_e_registra_uma_vez() {
        let (_d, mut con) = banco();
        com_tags(&con);
        pedir(&mut con, "renameTag", json!({"old": "casa", "newTag": "lar"})).unwrap();
        let n: i64 = con.query_row("SELECT count(*) FROM records_tags WHERE tag_name = 'lar'", [], |r| r.get(0)).unwrap();
        let avulsa: i64 = con.query_row("SELECT count(*) FROM fork_tags WHERE name = 'lar'", [], |r| r.get(0)).unwrap();
        assert_eq!((n, avulsa), (2, 1));
        assert_eq!(entradas(&con), vec![("Editou".to_string(), "tags".to_string(), "casa → lar".to_string())]);
    }

    #[test]
    fn apagar_e_avulsas() {
        let (_d, mut con) = banco();
        com_tags(&con);
        pedir(&mut con, "deleteTag", json!({"tagToDelete": "casa"})).unwrap();
        assert_eq!(contar(&con, "records_tags"), 2);
        assert_eq!(entradas(&con), vec![("Excluiu".to_string(), "tags".to_string(), "casa".to_string())]);
        pedir(&mut con, "addStandaloneTags", json!({"tags": [" nova ", "", "banco"]})).unwrap();
        assert_eq!(contar(&con, "fork_tags"), 2);
    }
}
