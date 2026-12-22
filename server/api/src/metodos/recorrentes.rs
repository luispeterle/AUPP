//! Recorrentes: `getRecurrentRecordPatterns`… `getEstimateLinks`, os métodos de `ApiDatabase`. O id (uuid) vem do app.

use rusqlite::Connection;
use rusqlite::types::Value as Sql;
use serde_json::{Value, json};

use super::util::{arg, atualizar, inserir, inteiro, linha, linhas, objeto, sql};
use super::{Contexto, Resposta};
use crate::bancos::Erro;
use crate::historico::registrando;

const MUDA: [&str; 1] = ["recurrent_record_patterns"];

const COM_CATEGORIA: &str = "SELECT m.*, c.name, c.color, c.category_type, c.icon, c.icon_emoji, c.is_archived, m.tags FROM recurrent_record_patterns as m \
     LEFT JOIN categories as c ON m.category_name = c.name AND m.category_type = c.category_type";

pub fn chamar(con: &mut Connection, m: &str, a: &Value, ctx: &Contexto) -> Option<Result<Resposta, Erro>> {
    Some(match m {
        "getRecurrentRecordPatterns" => linhas(con, COM_CATEGORIA, []).map(Resposta::leitura),
        "getRecurrentRecordPattern" => (|| linha(con, &format!("{COM_CATEGORIA} WHERE m.id = ?1"), [sql(arg(a, "id")?)]))().map(Resposta::leitura),
        "getEstimateLinks" => (|| {
            let mut st = con.prepare_cached("SELECT estimate_link FROM records WHERE estimate_link IS NOT NULL")?;
            let lista: Vec<String> = st.query_map([], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
            Ok(json!(lista))
        })()
        .map(Resposta::leitura),
        "addRecurrentRecordPattern" => (|| {
            let p = objeto(a, "pattern")?;
            let id = registrando(con, &ctx.aparelho, |tx, _| inserir(tx, "recurrent_record_patterns", p, ""))?;
            Ok(Resposta { valor: id.into(), mudou: MUDA.to_vec() })
        })(),
        "updateRecordPatternById" => (|| {
            let (id, p) = (sql(arg(a, "id")?), objeto(a, "pattern")?);
            let n = registrando(con, &ctx.aparelho, |tx, _| atualizar(tx, "recurrent_record_patterns", p, "id = ?", &[id]))?;
            Ok(Resposta { valor: json!(n), mudou: MUDA.to_vec() })
        })(),
        "deleteRecurrentRecordPatternById" => (|| {
            let id = sql(arg(a, "id")?);
            registrando(con, &ctx.aparelho, |tx, _| Ok(tx.execute("DELETE FROM recurrent_record_patterns WHERE id = ?1", [id])?))?;
            Ok(Resposta { valor: Value::Null, mudou: MUDA.to_vec() })
        })(),
        "deleteFutureRecordsByPatternId" => (|| {
            let (id, desde) = (sql(arg(a, "recurrentPatternId")?), inteiro(a, "startingDate")?);
            registrando(con, &ctx.aparelho, |tx, _| {
                Ok(tx.execute("DELETE FROM records WHERE recurrence_id = ?1 AND datetime >= ?2", [id, Sql::Integer(desde)])?)
            })?;
            Ok(Resposta {
                valor: Value::Null,
                mudou: vec!["records", "records_tags"],
            })
        })(),
        _ => return None,
    })
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::metodos::teste::{banco, contar, entradas, pedir};
    use serde_json::json;

    fn padrao(id: &str, titulo: &str) -> Value {
        json!({"id": id, "title": titulo, "value": -100.0, "datetime": 1000, "timezone": "America/Sao_Paulo", "category_name": "Casa", "category_type": 0,
               "description": null, "recurrent_period": 1, "last_update": null, "end_date": null, "tags": "fixo", "wallet_id": 1})
    }

    #[test]
    fn criar_ler_editar_apagar() {
        let (_d, mut con) = banco();
        con.execute("INSERT INTO categories (name, category_type, icon_emoji) VALUES ('Casa', 0, '🏠')", []).unwrap();
        pedir(&mut con, "addRecurrentRecordPattern", json!({"pattern": padrao("r1", "Aluguel")})).unwrap();
        let todos = pedir(&mut con, "getRecurrentRecordPatterns", json!({})).unwrap();
        assert_eq!((todos[0]["title"].as_str(), todos[0]["icon_emoji"].as_str(), todos[0]["tags"].as_str()), (Some("Aluguel"), Some("🏠"), Some("fixo")));
        let n = pedir(&mut con, "updateRecordPatternById", json!({"id": "r1", "pattern": padrao("r1", "Aluguel novo")})).unwrap();
        assert_eq!(n, json!(1));
        assert_eq!(pedir(&mut con, "getRecurrentRecordPattern", json!({"id": "r1"})).unwrap()["title"], "Aluguel novo");
        pedir(&mut con, "deleteRecurrentRecordPatternById", json!({"id": "r1"})).unwrap();
        assert_eq!(contar(&con, "recurrent_record_patterns"), 0);
        let acoes: Vec<String> = entradas(&con).into_iter().map(|e| e.0).collect();
        assert_eq!(acoes, vec!["Criou", "Editou", "Excluiu"]);
    }

    #[test]
    fn apagar_futuros_e_estimativas() {
        let (_d, mut con) = banco();
        con.execute_batch(
            "INSERT INTO records (datetime, value, title, recurrence_id) VALUES (100, -1.0, 'Passado', 'r1'), (200, -1.0, 'Futuro', 'r1'), (300, -1.0, 'Outro', 'r2');
             INSERT INTO records (datetime, value, title, estimate_link) VALUES (1, -1.0, 'Est', 'e:1');",
        )
        .unwrap();
        pedir(&mut con, "deleteFutureRecordsByPatternId", json!({"recurrentPatternId": "r1", "startingDate": 150})).unwrap();
        assert_eq!(contar(&con, "records"), 3);
        assert_eq!(pedir(&mut con, "getEstimateLinks", json!({})).unwrap(), json!(["e:1"]));
    }
}
