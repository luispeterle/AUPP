//! Lançamentos: `getRecordById`… `deleteDatabase`, como em `SqliteDatabase`. As datas chegam já em ms UTC: a
//! conta com o fuso (e o filtro do intervalo pelo fuso de cada lançamento) fica no app, como antes.

use std::collections::BTreeSet;

use rusqlite::types::Value as Sql;
use rusqlite::{Connection, Transaction};
use serde_json::{Map, Value, json};

use super::categorias::garantir;
use super::util::{arg, atualizar, inserir, inteiro, linha, linhas, lista, objeto, sql};
use super::{Contexto, Resposta};
use crate::bancos::Erro;
use crate::historico::registrando;

/// Prefixo do `dinzo_id` da parte paga com uma caixinha (`Record.splitPrefix`).
const PARTE_DIVIDIDA: &str = "livre:split:";
/// A carteira que o banco vazio ganha (`SqliteMigrationService.defaultWalletName`).
const CARTEIRA_PADRAO: &str = "Conta corrente";

/// As colunas que um lote grava, na ordem de `SqliteDatabase._insertColumns`.
const COLUNAS: [&str; 16] = [
    "title",
    "value",
    "datetime",
    "timezone",
    "category_name",
    "category_type",
    "description",
    "recurrence_id",
    "wallet_id",
    "transfer_wallet_id",
    "dinzo_id",
    "dinzo_snapshot",
    "estimate_link",
    "refund_link",
    "budget_group",
    "iof_link",
];

const COM_CATEGORIA_E_TAGS: &str = "SELECT m.*, c.name, c.color, c.category_type, c.icon, c.icon_emoji, c.is_archived, GROUP_CONCAT(rt.tag_name) AS tags \
     FROM records AS m LEFT JOIN categories AS c ON m.category_name = c.name AND m.category_type = c.category_type \
     LEFT JOIN records_tags AS rt ON m.id = rt.record_id";

const MUDA: [&str; 3] = ["records", "records_tags", "categories"];

fn mudou(valor: Value) -> Resposta {
    Resposta { valor, mudou: MUDA.to_vec() }
}

fn por_ids(ids: &[Value]) -> (String, Vec<Sql>) {
    (vec!["?"; ids.len()].join(","), ids.iter().map(sql).collect())
}

fn etiquetas(tags: &[Value]) -> impl Iterator<Item = &str> {
    tags.iter().filter_map(Value::as_str).filter(|t| !t.trim().is_empty())
}

/// `addRecord`: a categoria passa a existir se faltava; as etiquetas vazias ficam de fora.
fn gravar(tx: &Transaction, r: &Map<String, Value>, tags: &[Value], categoria: Option<&Map<String, Value>>) -> Result<i64, Erro> {
    if let Some(c) = categoria {
        garantir(tx, c)?;
    }
    let id = inserir(tx, "records", r, "")?;
    for t in etiquetas(tags) {
        tx.execute("INSERT OR IGNORE INTO records_tags (record_id, tag_name) VALUES (?1, ?2)", (id, t))?;
    }
    Ok(id)
}

fn valores(r: &Map<String, Value>) -> Vec<Sql> {
    COLUNAS.iter().map(|c| sql(r.get(*c).unwrap_or(&Value::Null))).collect()
}

fn maior_id(tx: &Transaction) -> Result<i64, Erro> {
    Ok(tx.query_row("SELECT COALESCE(MAX(id), 0) FROM records", [], |r| r.get(0))?)
}

/// `_attachTags`: cada lançamento do lote acha a sua linha (entre as que entraram depois de [depois_de]), e cada
/// linha serve uma vez só, para iguais (três pedágios iguais no mesmo dia) ganharem cada um as suas etiquetas.
fn etiquetar(tx: &Transaction, lote: &[Value], depois_de: i64) -> Result<(), Erro> {
    let mut usadas = BTreeSet::new();
    for item in lote {
        let tags = item["tags"].as_array().map(Vec::as_slice).unwrap_or(&[]);
        if tags.is_empty() {
            continue;
        }
        let r = item["record"].as_object().ok_or_else(|| Erro::Argumento("records: cada item tem record".into()))?;
        let campo = |c: &str| sql(r.get(c).unwrap_or(&Value::Null));
        let mut st = tx.prepare_cached(
            "SELECT id FROM records WHERE id > ? AND datetime = ? AND value IS ? AND title IS ? AND category_name IS ? AND category_type IS ? \
             AND wallet_id IS ? AND transfer_wallet_id IS ? AND dinzo_id IS ? AND COALESCE(description, '') = COALESCE(?, '') ORDER BY id",
        )?;
        let args = [
            Sql::Integer(depois_de),
            campo("datetime"),
            campo("value"),
            campo("title"),
            campo("category_name"),
            campo("category_type"),
            campo("wallet_id"),
            campo("transfer_wallet_id"),
            campo("dinzo_id"),
            campo("description"),
        ];
        let ids: Vec<i64> = st.query_map(rusqlite::params_from_iter(args), |l| l.get(0))?.collect::<rusqlite::Result<_>>()?;
        // Nenhuma: ficou de fora por já existir.
        let Some(id) = ids.into_iter().find(|i| !usadas.contains(i)) else { continue };
        usadas.insert(id);
        for t in etiquetas(tags) {
            tx.execute("INSERT OR IGNORE INTO records_tags (record_id, tag_name) VALUES (?1, ?2)", (id, t))?;
        }
    }
    Ok(())
}

/// Os lançamentos do lote em [tx] (`addRecordsInBatch` com [checar], `…NoDuplicateCheck` sem), com as etiquetas.
pub fn inserir_lote(tx: &Transaction, itens: &[Value], checar: bool) -> Result<(), Erro> {
    let depois_de = maior_id(tx)?;
    let colunas = COLUNAS.join(", ");
    let marcas = vec!["?"; COLUNAS.len()].join(", ");
    for item in itens {
        let r = item["record"].as_object().ok_or_else(|| Erro::Argumento("records: cada item tem record".into()))?;
        let mut v = valores(r);
        let dinzo = sql(r.get("dinzo_id").unwrap_or(&Value::Null));
        if checar {
            // O que já estava antes deste lote (o mesmo backup restaurado duas vezes) fica de fora: da Dinzo pelo
            // dinzo_id, os outros pelos campos. Iguais dentro do lote entram todos.
            let campo = |c: &str| sql(r.get(c).unwrap_or(&Value::Null));
            v.extend([
                Sql::Integer(depois_de),
                dinzo.clone(),
                dinzo.clone(),
                dinzo,
                campo("datetime"),
                campo("value"),
                campo("title"),
                campo("category_name"),
                campo("category_type"),
                campo("wallet_id"),
                campo("description"),
            ]);
            tx.prepare_cached(&format!(
                "INSERT INTO records ({colunas}) SELECT {marcas} WHERE NOT EXISTS (SELECT 1 FROM records WHERE id <= ? AND ((? IS NOT NULL AND dinzo_id = ?) \
                 OR (? IS NULL AND datetime = ? AND value = ? AND title IS ? AND category_name IS ? AND category_type IS ? AND wallet_id IS ? \
                 AND COALESCE(description, '') = COALESCE(?, ''))))"
            ))?
            .execute(rusqlite::params_from_iter(v))?;
        } else {
            // Uma transação da Dinzo que já está aqui continua um lançamento só: fica de fora, sem falhar o lote.
            let ou = if dinzo == Sql::Null { "" } else { " OR IGNORE" };
            tx.prepare_cached(&format!("INSERT{ou} INTO records ({colunas}) VALUES ({marcas})"))?
                .execute(rusqlite::params_from_iter(v))?;
        }
    }
    etiquetar(tx, itens, depois_de)
}

fn lote(con: &mut Connection, a: &Value, ctx: &Contexto, checar: bool) -> Result<Resposta, Erro> {
    let itens = lista(a, "records")?;
    registrando(con, &ctx.aparelho, |tx, reg| {
        reg.sem_automatico();
        reg.anotar("Criou", "records", &format!("{} itens", itens.len()));
        inserir_lote(tx, itens, checar)
    })?;
    Ok(mudou(Value::Null))
}

fn apagar(con: &mut Connection, ctx: &Contexto, ids: &[Value]) -> Result<Resposta, Erro> {
    if ids.is_empty() {
        return Ok(Resposta::leitura(Value::Null));
    }
    let (marcas, args) = por_ids(ids);
    registrando(con, &ctx.aparelho, |tx, _| {
        // A parte paga com caixinha vai junto: nada fica movendo dinheiro de um lançamento que não existe mais.
        tx.execute(
            &format!(
                "DELETE FROM records WHERE dinzo_id IN (SELECT '{PARTE_DIVIDIDA}' || dinzo_id FROM records WHERE id IN ({marcas}) AND dinzo_id IS NOT NULL)"
            ),
            rusqlite::params_from_iter(args.iter()),
        )?;
        tx.execute(&format!("DELETE FROM records WHERE id IN ({marcas})"), rusqlite::params_from_iter(args.iter()))?;
        Ok(())
    })?;
    Ok(mudou(Value::Null))
}

pub fn chamar(con: &mut Connection, m: &str, a: &Value, ctx: &Contexto) -> Option<Result<Resposta, Erro>> {
    Some(match m {
        "getRecordById" => (|| linha(con, &format!("{COM_CATEGORIA_E_TAGS} WHERE m.id = ?1 GROUP BY m.id"), [inteiro(a, "id")?]))().map(Resposta::leitura),
        "getAllRecords" => linhas(
            con,
            "SELECT m.*, c.name, c.color, c.category_type, c.icon, c.icon_emoji, GROUP_CONCAT(rt.tag_name) AS tags FROM records AS m \
             LEFT JOIN categories AS c ON m.category_name = c.name AND m.category_type = c.category_type LEFT JOIN records_tags AS rt ON m.id = rt.record_id GROUP BY m.id",
            [],
        )
        .map(Resposta::leitura),
        "getCountRecords" => (|| Ok(json!(con.query_row("SELECT COUNT(*) FROM records", [], |r| r.get::<_, i64>(0))?)))().map(Resposta::leitura),
        "getAllRecordsInInterval" => (|| {
            linhas(con, &format!("{COM_CATEGORIA_E_TAGS} WHERE m.datetime >= ?1 AND m.datetime <= ?2 GROUP BY m.id"), (inteiro(a, "fromUnix")?, inteiro(a, "toUnix")?))
        })()
        .map(Resposta::leitura),
        "getMatchingRecord" => (|| {
            let titulo = arg(a, "title")?;
            let base = "SELECT m.*, c.name, c.color, c.category_type, c.icon, c.icon_emoji FROM records as m LEFT JOIN categories as c ON m.category_name = c.name \
                        WHERE m.datetime = ? AND m.value = ? AND";
            let fim = "c.name = ? AND c.category_type = ?";
            let (datetime, valor, nome, tipo) = (sql(arg(a, "datetime")?), sql(arg(a, "value")?), sql(arg(a, "categoryName")?), sql(arg(a, "categoryType")?));
            if titulo.is_null() {
                linha(con, &format!("{base} m.title IS NULL AND {fim}"), rusqlite::params_from_iter([datetime, valor, nome, tipo]))
            } else {
                linha(con, &format!("{base} m.title = ? AND {fim}"), rusqlite::params_from_iter([datetime, valor, sql(titulo), nome, tipo]))
            }
        })()
        .map(Resposta::leitura),
        "getDateTimeFirstRecord" => linha(
            con,
            "SELECT m.*, c.name, c.color, c.category_type, c.icon, c.icon_emoji FROM records as m LEFT JOIN categories as c \
             ON m.category_name = c.name AND m.category_type = c.category_type ORDER BY m.datetime ASC LIMIT 1",
            [],
        )
        .map(Resposta::leitura),
        "suggestedRecordTitles" => (|| {
            let busca = format!("%{}%", arg(a, "search")?.as_str().unwrap_or(""));
            let mut st = con.prepare_cached("SELECT DISTINCT m.title FROM records as m WHERE m.title LIKE ?1 AND m.category_name = ?2")?;
            let titulos: Vec<Option<String>> = st.query_map((busca, arg(a, "categoryName")?.as_str()), |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
            Ok(json!(titulos))
        })()
        .map(Resposta::leitura),
        "getAggregatedRecordsByTagInInterval" => (|| {
            linhas(
                con,
                "SELECT rt.tag_name AS key, SUM(r.value) AS value FROM records_tags AS rt INNER JOIN records AS r ON rt.record_id = r.id \
                 WHERE r.datetime >= ?1 AND r.datetime <= ?2 GROUP BY rt.tag_name ORDER BY value DESC",
                (inteiro(a, "fromUnix")?, inteiro(a, "toUnix")?),
            )
        })()
        .map(Resposta::leitura),
        "addRecord" => (|| {
            let (r, tags, categoria) = (objeto(a, "record")?, lista(a, "tags")?, a.get("category").and_then(Value::as_object));
            let id = registrando(con, &ctx.aparelho, |tx, _| gravar(tx, r, tags, categoria))?;
            Ok(mudou(id.into()))
        })(),
        "addRecordsInBatch" => lote(con, a, ctx, true),
        "addRecordsInBatchNoDuplicateCheck" => lote(con, a, ctx, false),
        "updateRecordById" => (|| {
            let (id, r, tags) = (inteiro(a, "id")?, objeto(a, "record")?, lista(a, "tags")?);
            let n = registrando(con, &ctx.aparelho, |tx, _| {
                let n = atualizar(tx, "records", r, "id = ?", &[Sql::Integer(id)])?;
                tx.execute("DELETE FROM records_tags WHERE record_id = ?1", [id])?;
                for t in etiquetas(tags) {
                    tx.execute("INSERT OR IGNORE INTO records_tags (record_id, tag_name) VALUES (?1, ?2)", (id, t))?;
                }
                Ok(n)
            })?;
            Ok(mudou(json!(n)))
        })(),
        "deleteRecordById" => (|| apagar(con, ctx, std::slice::from_ref(arg(a, "id")?)))(),
        "deleteRecordsInBatch" => (|| apagar(con, ctx, lista(a, "ids")?))(),
        "updateRecordWalletInBatch" => (|| {
            let ids = lista(a, "ids")?;
            if ids.is_empty() {
                return Ok(Resposta::leitura(Value::Null));
            }
            let (marcas, mut args) = por_ids(ids);
            args.insert(0, sql(arg(a, "walletId")?));
            registrando(con, &ctx.aparelho, |tx, _| Ok(tx.execute(&format!("UPDATE records SET wallet_id = ? WHERE id IN ({marcas})"), rusqlite::params_from_iter(args))?))?;
            Ok(mudou(Value::Null))
        })(),
        "duplicateRecordsInBatch" => (|| {
            let ids = lista(a, "ids")?;
            let agora = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as i64;
            registrando(con, &ctx.aparelho, |tx, _| {
                for id in ids {
                    let original = linha(tx, &format!("{COM_CATEGORIA_E_TAGS} WHERE m.id = ?1 GROUP BY m.id"), [sql(id)])?;
                    let Some(o) = original.as_object() else { continue };
                    let copia: Map<String, Value> = [
                        ("id", Value::Null),
                        ("value", o["value"].clone()),
                        ("title", o["title"].clone()),
                        ("category_name", o["category_name"].clone()),
                        ("category_type", o["category_type"].clone()),
                        ("datetime", agora.into()),
                        ("timezone", o["timezone"].clone()),
                        ("description", o["description"].clone()),
                        ("recurrence_id", o["recurrence_id"].clone()),
                        ("wallet_id", o["wallet_id"].clone()),
                        ("transfer_wallet_id", o["transfer_wallet_id"].clone()),
                    ]
                    .into_iter()
                    .map(|(k, v)| (k.to_string(), v))
                    .collect();
                    let tags: Vec<Value> = o["tags"].as_str().map(|t| t.split(',').map(|s| Value::from(s.to_string())).collect()).unwrap_or_default();
                    gravar(tx, &copia, &tags, None)?;
                }
                Ok(())
            })?;
            Ok(mudou(Value::Null))
        })(),
        "deleteDatabase" => (|| {
            if a["confirmar"] != "APAGAR" {
                return Err(Erro::Argumento("Apagar todos os dados precisa de confirmação".into()));
            }
            registrando(con, &ctx.aparelho, |tx, reg| {
                reg.sem_automatico();
                for t in ["records", "records_tags", "recurrent_record_patterns", "categories", "wallets"] {
                    tx.execute(&format!("DELETE FROM {t}"), [])?;
                    tx.execute("UPDATE sqlite_sequence SET seq = 0 WHERE name = ?1", [t])?;
                }
                tx.execute("INSERT INTO wallets (name, is_default, is_predefined, sort_order) VALUES (?1, 1, 1, 0)", [CARTEIRA_PADRAO])?;
                Ok(())
            })?;
            Ok(Resposta { valor: Value::Null, mudou: vec!["records", "records_tags", "recurrent_record_patterns", "categories", "wallets"] })
        })(),
        _ => return None,
    })
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::metodos::teste::{banco, contar, entradas, pedir};
    use serde_json::json;

    fn rec(titulo: &str, valor: f64, quando: i64) -> Value {
        json!({"id": null, "title": titulo, "value": valor, "datetime": quando, "timezone": "America/Sao_Paulo", "category_name": "Mercado", "category_type": 0,
               "description": null, "recurrence_id": null, "wallet_id": 1, "transfer_wallet_id": null, "dinzo_id": null, "dinzo_snapshot": null,
               "estimate_link": null, "refund_link": null, "budget_group": null})
    }

    fn mercado() -> Value {
        json!({"name": "Mercado", "category_type": 0, "last_used": null, "record_count": 0, "color": null, "is_archived": 0, "icon_emoji": null, "sort_order": 0, "parent_name": null})
    }

    fn tags_de(con: &Connection, id: i64) -> Vec<String> {
        let mut st = con.prepare("SELECT tag_name FROM records_tags WHERE record_id = ?1 ORDER BY tag_name").unwrap();
        st.query_map([id], |r| r.get(0)).unwrap().map(Result::unwrap).collect()
    }

    #[test]
    fn add_record_cria_a_categoria_e_as_tags() {
        let (_d, mut con) = banco();
        let id = pedir(&mut con, "addRecord", json!({"record": rec("Pão", -5.0, 1000), "tags": ["casa", " ", "viagem"], "category": mercado()})).unwrap();
        let id = id.as_i64().unwrap();
        assert_eq!(contar(&con, "categories"), 1);
        assert_eq!(tags_de(&con, id), vec!["casa", "viagem"]);
        assert_eq!(entradas(&con).last().unwrap().0, "Criou");
    }

    #[test]
    fn update_troca_as_tags() {
        let (_d, mut con) = banco();
        let id = pedir(&mut con, "addRecord", json!({"record": rec("Pão", -5.0, 1000), "tags": ["casa"], "category": mercado()})).unwrap();
        let mut r = rec("Pão francês", -6.0, 1000);
        r["id"] = id.clone();
        let n = pedir(&mut con, "updateRecordById", json!({"id": id, "record": r, "tags": ["lar"]})).unwrap();
        assert_eq!(n, json!(1));
        assert_eq!(tags_de(&con, id.as_i64().unwrap()), vec!["lar"]);
        let lido = pedir(&mut con, "getRecordById", json!({"id": id})).unwrap();
        assert_eq!((lido["title"].as_str(), lido["tags"].as_str()), (Some("Pão francês"), Some("lar")));
    }

    #[test]
    fn delete_apaga_a_parte_paga_com_caixinha() {
        let (_d, mut con) = banco();
        let mut compra = rec("Compra", -100.0, 1000);
        compra["dinzo_id"] = "tx1".into();
        let id = pedir(&mut con, "addRecord", json!({"record": compra, "tags": [], "category": mercado()})).unwrap();
        let mut parte = rec("Parte", 30.0, 1000);
        parte["dinzo_id"] = "livre:split:tx1".into();
        pedir(&mut con, "addRecord", json!({"record": parte, "tags": [], "category": mercado()})).unwrap();
        pedir(&mut con, "deleteRecordById", json!({"id": id})).unwrap();
        assert_eq!(contar(&con, "records"), 0);
    }

    #[test]
    fn lote_nao_repete_o_que_ja_existia_e_cada_igual_ganha_suas_tags() {
        let (_d, mut con) = banco();
        let pedagio = |t: &str| json!({"record": rec("Pedágio", -7.5, 5000), "tags": [t]});
        let lote = json!({"records": [pedagio("a"), pedagio("b"), pedagio("c")]});
        pedir(&mut con, "addRecordsInBatch", lote.clone()).unwrap();
        assert_eq!(contar(&con, "records"), 3);
        let tags: Vec<String> = {
            let mut st = con.prepare("SELECT tag_name FROM records_tags ORDER BY record_id").unwrap();
            st.query_map([], |r| r.get(0)).unwrap().map(Result::unwrap).collect()
        };
        assert_eq!(tags, vec!["a", "b", "c"]);
        // O mesmo backup de novo: nada entra.
        pedir(&mut con, "addRecordsInBatch", lote).unwrap();
        assert_eq!(contar(&con, "records"), 3);
        assert_eq!(entradas(&con)[0], ("Criou".to_string(), "records".to_string(), "3 itens".to_string()));
    }

    #[test]
    fn lote_guarda_o_vinculo_do_iof() {
        let (_d, mut con) = banco();
        let mut iof = rec("IOF", -0.35, 1);
        iof["iof_link"] = json!("{\"compra\":{}}");
        pedir(&mut con, "addRecordsInBatch", json!({"records": [{"record": iof, "tags": []}]})).unwrap();
        let v: String = con.query_row("SELECT iof_link FROM records", [], |r| r.get(0)).unwrap();
        assert_eq!(v, "{\"compra\":{}}");
    }

    #[test]
    fn lote_sem_checagem_ignora_dinzo_repetido() {
        let (_d, mut con) = banco();
        let mut d = rec("Dinzo", -1.0, 1);
        d["dinzo_id"] = "x".into();
        let lote = json!({"records": [{"record": d.clone(), "tags": []}, {"record": d, "tags": []}, {"record": rec("Mão", -1.0, 1), "tags": []}, {"record": rec("Mão", -1.0, 1), "tags": []}]});
        pedir(&mut con, "addRecordsInBatchNoDuplicateCheck", lote).unwrap();
        assert_eq!(contar(&con, "records"), 3);
    }

    #[test]
    fn duplicar_mudar_carteira_e_apagar_em_lote() {
        let (_d, mut con) = banco();
        let a = pedir(&mut con, "addRecord", json!({"record": rec("A", -1.0, 1), "tags": ["t"], "category": mercado()})).unwrap();
        let b = pedir(&mut con, "addRecord", json!({"record": rec("B", -2.0, 2), "tags": [], "category": mercado()})).unwrap();
        pedir(&mut con, "duplicateRecordsInBatch", json!({"ids": [a, b]})).unwrap();
        assert_eq!(contar(&con, "records"), 4);
        assert_eq!(contar(&con, "records_tags"), 2);
        pedir(&mut con, "updateRecordWalletInBatch", json!({"ids": [a, b], "walletId": 7})).unwrap();
        let n: i64 = con.query_row("SELECT count(*) FROM records WHERE wallet_id = 7", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 2);
        pedir(&mut con, "deleteRecordsInBatch", json!({"ids": [a, b]})).unwrap();
        assert_eq!(contar(&con, "records"), 2);
    }

    #[test]
    fn apagar_tudo_exige_confirmar() {
        let (_d, mut con) = banco();
        pedir(&mut con, "addRecord", json!({"record": rec("A", -1.0, 1), "tags": [], "category": mercado()})).unwrap();
        assert_eq!(pedir(&mut con, "deleteDatabase", json!({})).unwrap_err().codigo(), "argumento");
        pedir(&mut con, "deleteDatabase", json!({"confirmar": "APAGAR"})).unwrap();
        assert_eq!(contar(&con, "records"), 0);
        let nome: String = con.query_row("SELECT name FROM wallets", [], |r| r.get(0)).unwrap();
        assert_eq!(nome, "Conta corrente");
    }

    #[test]
    fn leituras() {
        let (_d, mut con) = banco();
        pedir(&mut con, "addRecord", json!({"record": rec("Pão", -5.0, 1000), "tags": ["casa", "x"], "category": mercado()})).unwrap();
        pedir(&mut con, "addRecord", json!({"record": rec("Leite", -3.0, 9000), "tags": ["casa"], "category": mercado()})).unwrap();
        assert_eq!(pedir(&mut con, "getCountRecords", json!({})).unwrap(), json!(2));
        let no_intervalo = pedir(&mut con, "getAllRecordsInInterval", json!({"fromUnix": 0, "toUnix": 5000})).unwrap();
        assert_eq!(no_intervalo.as_array().unwrap().len(), 1);
        assert_eq!(no_intervalo[0]["name"], "Mercado");
        assert_eq!(pedir(&mut con, "getAllRecords", json!({})).unwrap().as_array().unwrap().len(), 2);
        assert_eq!(pedir(&mut con, "getDateTimeFirstRecord", json!({})).unwrap()["title"], "Pão");
        let igual = json!({"datetime": 9000, "value": -3.0, "title": "Leite", "categoryName": "Mercado", "categoryType": 0});
        assert_eq!(pedir(&mut con, "getMatchingRecord", igual).unwrap()["title"], "Leite");
        assert_eq!(pedir(&mut con, "suggestedRecordTitles", json!({"search": "ei", "categoryName": "Mercado"})).unwrap(), json!(["Leite"]));
        let por_tag = pedir(&mut con, "getAggregatedRecordsByTagInInterval", json!({"fromUnix": 0, "toUnix": 10000})).unwrap();
        assert_eq!(por_tag, json!([{"key": "x", "value": -5.0}, {"key": "casa", "value": -8.0}]));
    }
}
