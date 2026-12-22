//! Carteiras: `getAllWallets`… `resetWalletOrderIndexes`, os métodos de `ApiDatabase`. O saldo vem calculado na linha
//! (`balance`).

use rusqlite::types::Value as Sql;
use rusqlite::{Connection, OptionalExtension, Transaction};
use serde_json::{Value, json};

use super::util::{arg, atualizar, inserir, inteiro, linha, linhas, lista, objeto, sql};
use super::{Contexto, Resposta};
use crate::bancos::Erro;
use crate::historico::registrando;

const MUDA: [&str; 1] = ["wallets"];

/// A carteira com o saldo: lançamentos dela, mais o que entrou por transferência, mais o inicial.
fn com_saldo(filtro_transferencia: &str, filtro_lancamento: &str, onde: &str, fim: &str) -> String {
    format!(
        "SELECT w.*, COALESCE(SUM(r.value), 0) + COALESCE((SELECT SUM(ABS(t.value)) FROM records t WHERE t.transfer_wallet_id = w.id {filtro_transferencia}), 0) \
         + w.initial_amount AS balance FROM wallets w LEFT JOIN records r ON r.wallet_id = w.id {filtro_lancamento} {onde} GROUP BY w.id {fim}"
    )
}

fn flag(tx: &Transaction, coluna: &str, id: i64) -> Result<bool, Erro> {
    Ok(tx
        .query_row(&format!("SELECT {coluna} FROM wallets WHERE id = ?1"), [id], |r| r.get::<_, Option<i64>>(0))
        .optional()?
        .flatten()
        == Some(1))
}

/// Sempre há uma carteira padrão entre as do dono principal.
fn garantir_padrao(tx: &Transaction) -> Result<(), Erro> {
    let proxima: Option<i64> = tx
        .query_row("SELECT id FROM wallets WHERE is_archived = 0 AND person IS NULL ORDER BY sort_order LIMIT 1", [], |r| r.get(0))
        .optional()?;
    if let Some(id) = proxima {
        tx.execute("UPDATE wallets SET is_default = 0 WHERE person IS NULL", [])?;
        tx.execute("UPDATE wallets SET is_default = 1 WHERE id = ?1", [id])?;
    }
    Ok(())
}

/// Sempre há uma carteira predefinida.
fn garantir_predefinida(tx: &Transaction) -> Result<(), Erro> {
    let tem: Option<i64> = tx.query_row("SELECT id FROM wallets WHERE is_predefined = 1", [], |r| r.get(0)).optional()?;
    if tem.is_none() {
        let proxima: Option<i64> = tx.query_row("SELECT id FROM wallets WHERE is_archived = 0 ORDER BY sort_order LIMIT 1", [], |r| r.get(0)).optional()?;
        if let Some(id) = proxima {
            tx.execute("UPDATE wallets SET is_predefined = 1 WHERE id = ?1", [id])?;
        }
    }
    Ok(())
}

fn sem_id(w: &serde_json::Map<String, Value>) -> serde_json::Map<String, Value> {
    w.iter().filter(|(k, _)| k.as_str() != "id").map(|(k, v)| (k.clone(), v.clone())).collect()
}

/// O nome e o saldo da carteira [id], se existe e não está arquivada.
pub fn nome_e_saldo(con: &Connection, id: i64) -> Result<Option<(String, f64)>, Erro> {
    let linha: Option<(String, f64, Option<i64>)> = con
        .query_row(&com_saldo("", "", "WHERE w.id = ?1", ""), [id], |r| {
            Ok((r.get("name")?, r.get::<_, Option<f64>>("balance")?.unwrap_or(0.0), r.get("is_archived")?))
        })
        .optional()?;
    Ok(linha.filter(|(_, _, arquivada)| *arquivada != Some(1)).map(|(n, s, _)| (n, s)))
}

pub fn chamar(con: &mut Connection, m: &str, a: &Value, ctx: &Contexto) -> Option<Result<Resposta, Erro>> {
    Some(match m {
        "getAllWallets" => linhas(con, &com_saldo("", "", "", "ORDER BY w.sort_order"), []).map(Resposta::leitura),
        "getWalletsBalanceAsOf" => (|| {
            let ate = inteiro(a, "asOfUnix")?;
            linhas(con, &com_saldo("AND t.datetime <= ?1", "AND r.datetime <= ?2", "", "ORDER BY w.sort_order"), (ate, ate))
        })()
        .map(Resposta::leitura),
        "getWalletById" => (|| linha(con, &com_saldo("", "", "WHERE w.id = ?1", ""), [inteiro(a, "id")?]))().map(Resposta::leitura),
        "getWalletByName" => (|| linha(con, &com_saldo("", "", "WHERE w.name = ?1", "ORDER BY w.id"), [sql(arg(a, "name")?)]))().map(Resposta::leitura),
        "getPredefinedWallet" => linha(con, &com_saldo("", "", "WHERE w.is_predefined = 1", "LIMIT 1"), []).map(Resposta::leitura),
        // O dono vem já resolvido pelo app (null = a pessoa principal).
        "getDefaultWallet" => {
            (|| linha(con, &com_saldo("", "", "WHERE w.is_default = 1 AND w.person IS ?1", "LIMIT 1"), [sql(arg(a, "owner")?)]))().map(Resposta::leitura)
        }
        "addWallet" => (|| {
            let w = sem_id(objeto(a, "wallet")?);
            let id = registrando(con, &ctx.aparelho, |tx, _| inserir(tx, "wallets", &w, ""))?;
            Ok(Resposta { valor: id.into(), mudou: MUDA.to_vec() })
        })(),
        "updateWallet" => (|| {
            let (id, w) = (inteiro(a, "id")?, sem_id(objeto(a, "wallet")?));
            registrando(con, &ctx.aparelho, |tx, _| atualizar(tx, "wallets", &w, "id = ?", &[Sql::Integer(id)]))?;
            Ok(Resposta { valor: Value::Null, mudou: MUDA.to_vec() })
        })(),
        "deleteWalletAndRecords" => (|| {
            let id = inteiro(a, "id")?;
            registrando(con, &ctx.aparelho, |tx, reg| {
                reg.ignorar("recurrent_record_patterns");
                let (padrao, predefinida) = (flag(tx, "is_default", id)?, flag(tx, "is_predefined", id)?);
                let recorrentes: Vec<String> = {
                    let mut st = tx.prepare("SELECT id FROM recurrent_record_patterns WHERE wallet_id = ?1")?;
                    st.query_map([id], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?
                };
                for t in ["records", "recurrent_record_patterns"] {
                    tx.execute(&format!("DELETE FROM {t} WHERE wallet_id = ?1"), [id])?;
                    tx.execute(&format!("DELETE FROM {t} WHERE transfer_wallet_id = ?1"), [id])?;
                }
                tx.execute("DELETE FROM wallets WHERE id = ?1", [id])?;
                if !recorrentes.is_empty() {
                    let marcas = vec!["?"; recorrentes.len()].join(",");
                    tx.execute(&format!("DELETE FROM records WHERE recurrence_id IN ({marcas})"), rusqlite::params_from_iter(&recorrentes))?;
                }
                if padrao {
                    garantir_padrao(tx)?;
                }
                if predefinida {
                    garantir_predefinida(tx)?;
                }
                Ok(())
            })?;
            Ok(Resposta {
                valor: Value::Null,
                mudou: vec!["wallets", "records", "records_tags", "recurrent_record_patterns"],
            })
        })(),
        "moveRecordsToWallet" => (|| {
            let (de, para) = (inteiro(a, "fromId")?, inteiro(a, "toId")?);
            registrando(con, &ctx.aparelho, |tx, reg| {
                reg.ignorar("recurrent_record_patterns");
                for t in ["records", "recurrent_record_patterns"] {
                    // As transferências entre as duas deixam de fazer sentido.
                    tx.execute(&format!("DELETE FROM {t} WHERE wallet_id = ?1 AND transfer_wallet_id = ?2"), (de, para))?;
                    tx.execute(&format!("DELETE FROM {t} WHERE wallet_id = ?1 AND transfer_wallet_id = ?2"), (para, de))?;
                    tx.execute(&format!("UPDATE {t} SET wallet_id = ?1 WHERE wallet_id = ?2"), (para, de))?;
                    tx.execute(&format!("UPDATE {t} SET transfer_wallet_id = ?1 WHERE transfer_wallet_id = ?2"), (para, de))?;
                }
                Ok(())
            })?;
            Ok(Resposta {
                valor: Value::Null,
                mudou: vec!["records", "records_tags", "recurrent_record_patterns"],
            })
        })(),
        "archiveWallet" => (|| {
            let (id, arquivar) = (inteiro(a, "id")?, arg(a, "isArchived")?.as_bool().unwrap_or(false));
            registrando(con, &ctx.aparelho, |tx, _| {
                let (padrao, predefinida) = (flag(tx, "is_default", id)?, flag(tx, "is_predefined", id)?);
                tx.execute("UPDATE wallets SET is_archived = ?1 WHERE id = ?2", (arquivar as i64, id))?;
                if arquivar && padrao {
                    garantir_padrao(tx)?;
                }
                if arquivar && predefinida {
                    garantir_predefinida(tx)?;
                }
                Ok(())
            })?;
            Ok(Resposta { valor: Value::Null, mudou: MUDA.to_vec() })
        })(),
        "setDefaultWallet" => (|| {
            let id = inteiro(a, "id")?;
            registrando(con, &ctx.aparelho, |tx, reg| {
                reg.sem_automatico();
                tx.execute("UPDATE wallets SET is_default = 0 WHERE person IS (SELECT person FROM wallets WHERE id = ?1)", [id])?;
                tx.execute("UPDATE wallets SET is_default = 1 WHERE id = ?1", [id])?;
                Ok(())
            })?;
            Ok(Resposta { valor: Value::Null, mudou: MUDA.to_vec() })
        })(),
        "setPredefinedWallet" => (|| {
            let id = inteiro(a, "id")?;
            registrando(con, &ctx.aparelho, |tx, reg| {
                reg.sem_automatico();
                tx.execute("UPDATE wallets SET is_predefined = 0", [])?;
                tx.execute("UPDATE wallets SET is_predefined = 1 WHERE id = ?1", [id])?;
                Ok(())
            })?;
            Ok(Resposta { valor: Value::Null, mudou: MUDA.to_vec() })
        })(),
        "resetWalletOrderIndexes" => (|| {
            let ordem = lista(a, "ordered")?;
            registrando(con, &ctx.aparelho, |tx, reg| {
                reg.sem_automatico();
                for (i, id) in ordem.iter().enumerate() {
                    tx.execute("UPDATE wallets SET sort_order = ?1 WHERE id = ?2", (i as i64, sql(id)))?;
                }
                Ok(())
            })?;
            Ok(Resposta { valor: json!(null), mudou: MUDA.to_vec() })
        })(),
        _ => return None,
    })
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::metodos::teste::{banco, contar, entradas, pedir};
    use serde_json::json;

    fn carteira(nome: &str, inicial: f64, padrao: bool) -> Value {
        json!({"id": null, "name": nome, "color": null, "icon": 1, "icon_emoji": null, "initial_amount": inicial, "is_archived": 0,
               "is_default": padrao as i64, "is_predefined": padrao as i64, "sort_order": 0, "kind": "checking", "person": null})
    }

    fn com_carteiras(con: &mut Connection) -> (i64, i64) {
        let a = pedir(con, "addWallet", json!({"wallet": carteira("Conta", 100.0, true)})).unwrap().as_i64().unwrap();
        let b = pedir(con, "addWallet", json!({"wallet": carteira("Reserva", 0.0, false)})).unwrap().as_i64().unwrap();
        con.execute_batch(&format!(
            "INSERT INTO records (datetime, value, title, wallet_id) VALUES (10, -30.0, 'Mercado', {a});
             INSERT INTO records (datetime, value, title, wallet_id, transfer_wallet_id) VALUES (20, -50.0, 'Guardar', {a}, {b});
             INSERT INTO records (datetime, value, title, wallet_id) VALUES (30, 10.0, 'Juros', {b});"
        ))
        .unwrap();
        (a, b)
    }

    #[test]
    fn saldos() {
        let (_d, mut con) = banco();
        let (a, b) = com_carteiras(&mut con);
        let todas = pedir(&mut con, "getAllWallets", json!({})).unwrap();
        assert_eq!((todas[0]["balance"].as_f64(), todas[1]["balance"].as_f64()), (Some(20.0), Some(60.0)));
        let antes = pedir(&mut con, "getWalletsBalanceAsOf", json!({"asOfUnix": 15})).unwrap();
        assert_eq!((antes[0]["balance"].as_f64(), antes[1]["balance"].as_f64()), (Some(70.0), Some(0.0)));
        assert_eq!(pedir(&mut con, "getWalletById", json!({"id": b})).unwrap()["name"], "Reserva");
        assert_eq!(pedir(&mut con, "getWalletByName", json!({"name": "Conta"})).unwrap()["id"], a);
        assert_eq!(pedir(&mut con, "getPredefinedWallet", json!({})).unwrap()["id"], a);
        assert_eq!(pedir(&mut con, "getDefaultWallet", json!({"owner": null})).unwrap()["id"], a);
        assert_eq!(pedir(&mut con, "getDefaultWallet", json!({"owner": "outra"})).unwrap(), Value::Null);
    }

    #[test]
    fn apagar_a_padrao_leva_os_lancamentos_e_escolhe_outra() {
        let (_d, mut con) = banco();
        let (a, b) = com_carteiras(&mut con);
        pedir(&mut con, "deleteWalletAndRecords", json!({"id": a})).unwrap();
        assert_eq!((contar(&con, "wallets"), contar(&con, "records")), (1, 1));
        let (padrao, predef): (i64, i64) = con
            .query_row("SELECT is_default, is_predefined FROM wallets WHERE id = ?1", [b], |r| Ok((r.get(0)?, r.get(1)?)))
            .unwrap();
        assert_eq!((padrao, predef), (1, 1));
    }

    #[test]
    fn mover_lancamentos_apaga_as_transferencias_entre_as_duas() {
        let (_d, mut con) = banco();
        let (a, b) = com_carteiras(&mut con);
        pedir(&mut con, "moveRecordsToWallet", json!({"fromId": a, "toId": b})).unwrap();
        let n: i64 = con.query_row("SELECT count(*) FROM records WHERE wallet_id = ?1", [b], |r| r.get(0)).unwrap();
        assert_eq!((contar(&con, "records"), n), (2, 2));
    }

    #[test]
    fn arquivar_padrao_marcar_e_reordenar() {
        let (_d, mut con) = banco();
        let (a, b) = com_carteiras(&mut con);
        pedir(&mut con, "archiveWallet", json!({"id": a, "isArchived": true})).unwrap();
        let padrao: i64 = con.query_row("SELECT is_default FROM wallets WHERE id = ?1", [b], |r| r.get(0)).unwrap();
        assert_eq!(padrao, 1);
        pedir(&mut con, "setDefaultWallet", json!({"id": a})).unwrap();
        pedir(&mut con, "setPredefinedWallet", json!({"id": b})).unwrap();
        pedir(&mut con, "resetWalletOrderIndexes", json!({"ordered": [b, a]})).unwrap();
        let (pa, oa): (i64, i64) = con.query_row("SELECT is_default, sort_order FROM wallets WHERE id = ?1", [a], |r| Ok((r.get(0)?, r.get(1)?))).unwrap();
        assert_eq!((pa, oa), (1, 1));
        let antes = entradas(&con).len();
        let mut nova = carteira("Conta corrente", 5.0, true);
        nova["id"] = a.into();
        pedir(&mut con, "updateWallet", json!({"id": a, "wallet": nova})).unwrap();
        assert_eq!(entradas(&con).len(), antes + 1);
    }
}
