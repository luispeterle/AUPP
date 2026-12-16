//! O Histórico (`change_log`): o servidor registra o que cada pedido mudou à mão, com as regras de
//! `lib/services/database/change-log.dart`.
//!
//! Um gancho do SQLite (`preupdate_hook`) guarda como cada linha estava antes de mudar. Só as tabelas que o app
//! registra e só o que o pedido gravou direto (o que um gatilho muda fica de fora); as etiquetas entram no
//! lançamento como o campo `tags`. Um método pode anotar entradas próprias (renomear uma etiqueta) e desligar o
//! registro automático.

use std::collections::{BTreeMap, BTreeSet};
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use parking_lot::Mutex;
use rusqlite::hooks::{PreUpdateCase, PreUpdateNewValueAccessor, PreUpdateOldValueAccessor};
use rusqlite::types::ValueRef;
use rusqlite::{Connection, Transaction, params};
use serde_json::{Map, Value};

use crate::bancos::Erro;

/// As tabelas que o app registra no Histórico.
const REGISTRADAS: [&str; 4] = ["records", "categories", "wallets", "recurrent_record_patterns"];
/// Grande demais e refeito por toda sincronização: nunca útil para comparar.
const IGNORADOS: [&str; 2] = ["_rowid", "dinzo_snapshot"];
/// Acima disto, uma mudança em muitas linhas de uma vez vira contagem.
const DETALHADAS_MAX: usize = 20;
const DIAS_MAX: i64 = 365;
const MANTER_PELO_MENOS: i64 = 500;

/// O que o pedido quer além do automático.
#[derive(Default)]
pub struct Registro {
    anotacoes: Vec<(String, String, String)>,
    sem_automatico: bool,
    ignoradas: Vec<&'static str>,
}

impl Registro {
    /// Uma entrada sem antes nem depois (como `ChangeLog.tagChanged` e `createdMany`).
    pub fn anotar(&mut self, acao: &str, alvo: &str, titulo: &str) {
        self.anotacoes.push((acao.into(), alvo.into(), titulo.into()));
    }

    /// O pedido diz por conta própria o que fez ([anotar]); as linhas mudadas não entram.
    pub fn sem_automatico(&mut self) {
        self.sem_automatico = true;
    }

    /// O que esta tabela mudar não entra (o app de antes não registrava).
    pub fn ignorar(&mut self, tabela: &'static str) {
        self.ignoradas.push(tabela);
    }
}

#[derive(Clone, Copy, PartialEq)]
enum Op {
    Criou,
    Editou,
    Excluiu,
}

/// Como a linha estava antes (vazio quando foi criada, ou quando só as etiquetas mudaram).
struct Toque {
    op: Op,
    antes: Option<Vec<Value>>,
}

#[derive(Default)]
struct Captura {
    /// (tabela, rowid) → o primeiro toque do pedido nela.
    toques: BTreeMap<(String, i64), Toque>,
    /// Etiquetas que entraram e saíram, por lançamento.
    etiquetas: BTreeMap<i64, (BTreeSet<String>, BTreeSet<String>)>,
}

fn valor(v: ValueRef<'_>) -> Value {
    match v {
        ValueRef::Null | ValueRef::Blob(_) => Value::Null,
        ValueRef::Integer(i) => i.into(),
        ValueRef::Real(f) => serde_json::Number::from_f64(f).map(Value::Number).unwrap_or(Value::Null),
        ValueRef::Text(t) => String::from_utf8_lossy(t).into_owned().into(),
    }
}

fn antigos(a: &PreUpdateOldValueAccessor) -> Vec<Value> {
    (0..a.get_column_count()).map(|i| a.get_old_column_value(i).map(valor).unwrap_or(Value::Null)).collect()
}

fn etiqueta_de(valores: &[Value]) -> Option<(i64, String)> {
    Some((valores.first()?.as_i64()?, valores.get(1)?.as_str()?.to_string()))
}

fn novos(a: &PreUpdateNewValueAccessor) -> Vec<Value> {
    (0..a.get_column_count()).map(|i| a.get_new_column_value(i).map(valor).unwrap_or(Value::Null)).collect()
}

fn capturar(c: &mut Captura, tabela: &str, caso: &PreUpdateCase) {
    if tabela == "records_tags" {
        // Qualquer profundidade: o gatilho que apaga as etiquetas de um lançamento apagado também conta.
        let (saiu, entrou) = match caso {
            PreUpdateCase::Insert(n) => (None, etiqueta_de(&novos(n))),
            PreUpdateCase::Delete(o) => (etiqueta_de(&antigos(o)), None),
            PreUpdateCase::Update { old_value_accessor: o, new_value_accessor: n } => (etiqueta_de(&antigos(o)), etiqueta_de(&novos(n))),
            PreUpdateCase::Unknown => (None, None),
        };
        if let Some((id, tag)) = saiu {
            let par = c.etiquetas.entry(id).or_default();
            if !par.0.remove(&tag) {
                par.1.insert(tag);
            }
        }
        if let Some((id, tag)) = entrou {
            let par = c.etiquetas.entry(id).or_default();
            if !par.1.remove(&tag) {
                par.0.insert(tag);
            }
        }
        return;
    }
    if !REGISTRADAS.contains(&tabela) {
        return;
    }
    let (profundidade, rowid, toque) = match caso {
        PreUpdateCase::Insert(n) => (n.get_query_depth(), n.get_new_row_id(), Toque { op: Op::Criou, antes: None }),
        PreUpdateCase::Delete(o) => (o.get_query_depth(), o.get_old_row_id(), Toque { op: Op::Excluiu, antes: Some(antigos(o)) }),
        PreUpdateCase::Update { old_value_accessor: o, .. } => (o.get_query_depth(), o.get_old_row_id(), Toque { op: Op::Editou, antes: Some(antigos(o)) }),
        PreUpdateCase::Unknown => return,
    };
    if profundidade > 0 {
        return;
    }
    c.toques.entry((tabela.to_string(), rowid)).or_insert(toque);
}

fn agora_ms() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_millis() as i64
}

fn colunas(tx: &Transaction, tabela: &str) -> rusqlite::Result<Vec<String>> {
    let mut st = tx.prepare(&format!("PRAGMA table_info({tabela})"))?;
    st.query_map([], |r| r.get::<_, String>(1))?.collect()
}

fn etiquetas_texto(lista: &BTreeSet<String>) -> Value {
    if lista.is_empty() { Value::Null } else { lista.iter().cloned().collect::<Vec<_>>().join(", ").into() }
}

/// A linha como está agora, com as etiquetas (ordenadas) quando é um lançamento.
fn linha_atual(tx: &Transaction, tabela: &str, rowid: i64) -> rusqlite::Result<Option<Map<String, Value>>> {
    let cols = colunas(tx, tabela)?;
    let mut st = tx.prepare(&format!("SELECT * FROM {tabela} WHERE rowid = ?1"))?;
    let mut linhas = st.query([rowid])?;
    let Some(l) = linhas.next()? else { return Ok(None) };
    let mut m = Map::new();
    for (i, nome) in cols.iter().enumerate() {
        m.insert(nome.clone(), valor(l.get_ref(i)?));
    }
    if tabela == "records" {
        m.insert("tags".into(), etiquetas_texto(&etiquetas_de(tx, rowid)?));
    }
    Ok(Some(m))
}

fn etiquetas_de(tx: &Transaction, id: i64) -> rusqlite::Result<BTreeSet<String>> {
    let mut st = tx.prepare("SELECT tag_name FROM records_tags WHERE record_id = ?1")?;
    st.query_map([id], |r| r.get(0))?.collect()
}

fn limpo(m: &Map<String, Value>) -> Map<String, Value> {
    m.iter()
        .filter(|(k, v)| !IGNORADOS.contains(&k.as_str()) && !v.is_null())
        .map(|(k, v)| (k.clone(), v.clone()))
        .collect()
}

fn titulo_de(m: &Map<String, Value>) -> String {
    for chave in ["title", "name", "category_name", "id"] {
        match &m.get(chave) {
            Some(Value::String(s)) if !s.is_empty() => return s.clone(),
            Some(Value::Number(n)) => return n.to_string(),
            _ => {}
        }
    }
    String::new()
}

struct Entrada {
    acao: &'static str,
    titulo: String,
    antes: Option<Map<String, Value>>,
    depois: Option<Map<String, Value>>,
}

fn inserir(
    tx: &Transaction, aparelho: &str, acao: &str, alvo: &str, titulo: &str, antes: Option<&Map<String, Value>>, depois: Option<&Map<String, Value>>,
) -> rusqlite::Result<()> {
    let texto = |m: Option<&Map<String, Value>>| m.map(|m| Value::Object(m.clone()).to_string());
    tx.execute(
        "INSERT INTO change_log (at, device, action, target, title, before_values, after_values) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
        params![agora_ms(), aparelho, acao, alvo, titulo, texto(antes), texto(depois)],
    )?;
    Ok(())
}

/// Transforma o que o gancho pegou em entradas do Histórico.
fn registrar(tx: &Transaction, aparelho: &str, mut c: Captura, ignoradas: &[&str]) -> rusqlite::Result<()> {
    // Lançamentos em que só as etiquetas mudaram.
    for id in c.etiquetas.keys().copied().collect::<Vec<_>>() {
        c.toques.entry(("records".to_string(), id)).or_insert(Toque { op: Op::Editou, antes: None });
    }
    let mut por_tabela: BTreeMap<String, Vec<Entrada>> = BTreeMap::new();
    for ((tabela, rowid), toque) in c.toques {
        if ignoradas.contains(&tabela.as_str()) {
            continue;
        }
        let cols = colunas(tx, &tabela)?;
        let atual = linha_atual(tx, &tabela, rowid)?;
        let (entrou, saiu) = c.etiquetas.get(&rowid).filter(|_| tabela == "records").cloned().unwrap_or_default();
        let antes = match (&toque.antes, &atual) {
            (Some(v), _) => {
                let mut m: Map<String, Value> = cols.iter().cloned().zip(v.iter().cloned()).collect();
                if tabela == "records" {
                    // As de agora menos as que entraram, mais as que saíram.
                    let agora = atual.as_ref().map(|_| etiquetas_de(tx, rowid)).transpose()?.unwrap_or_default();
                    let velhas: BTreeSet<String> = agora.difference(&entrou).cloned().chain(saiu.iter().cloned()).collect();
                    m.insert("tags".into(), etiquetas_texto(&velhas));
                }
                Some(m)
            }
            (None, Some(a)) if toque.op == Op::Editou => {
                let mut m = a.clone();
                let agora = etiquetas_de(tx, rowid)?;
                let velhas: BTreeSet<String> = agora.difference(&entrou).cloned().chain(saiu.iter().cloned()).collect();
                m.insert("tags".into(), etiquetas_texto(&velhas));
                Some(m)
            }
            _ => None,
        };
        let entrada = match (toque.op, antes, atual) {
            (Op::Criou, _, Some(depois)) => Entrada {
                acao: "Criou",
                titulo: titulo_de(&depois),
                antes: None,
                depois: Some(limpo(&depois)),
            },
            (Op::Criou, _, None) => continue,
            (_, Some(antes), None) => Entrada {
                acao: "Excluiu",
                titulo: titulo_de(&antes),
                antes: Some(limpo(&antes)),
                depois: None,
            },
            (_, Some(antes), Some(depois)) => {
                let (a, d) = (limpo(&antes), limpo(&depois));
                let chaves: BTreeSet<&String> = a.keys().chain(d.keys()).filter(|k| a.get(*k) != d.get(*k)).collect();
                if chaves.is_empty() {
                    continue;
                }
                let so = |m: &Map<String, Value>| chaves.iter().filter_map(|k| m.get(*k).map(|v| ((*k).clone(), v.clone()))).collect::<Map<_, _>>();
                Entrada {
                    acao: "Editou",
                    titulo: titulo_de(&depois),
                    antes: Some(so(&a)),
                    depois: Some(so(&d)),
                }
            }
            (_, None, _) => continue,
        };
        por_tabela.entry(tabela).or_default().push(entrada);
    }
    for (tabela, entradas) in por_tabela {
        if entradas.len() > DETALHADAS_MAX {
            inserir(tx, aparelho, entradas[0].acao, &tabela, &format!("{} itens", entradas.len()), None, None)?;
            continue;
        }
        for e in entradas {
            inserir(tx, aparelho, e.acao, &tabela, &e.titulo, e.antes.as_ref(), e.depois.as_ref())?;
        }
    }
    Ok(())
}

/// Roda [f] numa transação e registra no Histórico o que ela mudou. Erro em [f]: nada fica, nem o Histórico.
pub fn registrando<T>(con: &mut Connection, aparelho: &str, f: impl FnOnce(&Transaction, &mut Registro) -> Result<T, Erro>) -> Result<T, Erro> {
    let captura = Arc::new(Mutex::new(Captura::default()));
    let para_o_gancho = captura.clone();
    con.preupdate_hook(Some(move |_, _: &str, tabela: &str, caso: &PreUpdateCase| capturar(&mut para_o_gancho.lock(), tabela, caso)))?;
    let resultado = (|| {
        let tx = con.transaction()?;
        let mut registro = Registro::default();
        let valor = f(&tx, &mut registro)?;
        let capturado = std::mem::take(&mut *captura.lock());
        if !registro.sem_automatico {
            registrar(&tx, aparelho, capturado, &registro.ignoradas)?;
        }
        for (acao, alvo, titulo) in &registro.anotacoes {
            inserir(&tx, aparelho, acao, alvo, titulo, None, None)?;
        }
        tx.commit()?;
        Ok(valor)
    })();
    con.preupdate_hook(None::<fn(rusqlite::hooks::Action, &str, &str, &PreUpdateCase)>)?;
    resultado
}

/// Tira o que tem mais de um ano, mas as últimas 500 ficam sempre (`ChangeLog.prune`).
pub fn podar(con: &Connection, agora: i64) -> rusqlite::Result<usize> {
    con.execute(
        "DELETE FROM change_log WHERE at < ?1 AND id NOT IN (SELECT id FROM change_log ORDER BY id DESC LIMIT ?2)",
        params![agora - DIAS_MAX * 24 * 60 * 60 * 1000, MANTER_PELO_MENOS],
    )
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::bancos::teste::banco_vazio;
    use rusqlite::params;
    use serde_json::json;

    fn banco() -> (tempfile::TempDir, Connection) {
        let dir = tempfile::tempdir().unwrap();
        let p = banco_vazio(dir.path(), "eu");
        let con = Connection::open(p).unwrap();
        con.execute("INSERT INTO categories (name, category_type) VALUES ('Mercado', 0)", []).unwrap();
        (dir, con)
    }

    fn lancamento(con: &Connection, titulo: &str) -> i64 {
        con.execute(
            "INSERT INTO records (datetime, value, title, category_name, category_type, dinzo_snapshot) VALUES (1, -10.0, ?1, 'Mercado', 0, '{}')",
            [titulo],
        )
        .unwrap();
        con.last_insert_rowid()
    }

    fn entradas(con: &Connection) -> Vec<(String, String, String, String, Option<String>, Option<String>)> {
        let mut st = con.prepare("SELECT device, action, target, title, before_values, after_values FROM change_log ORDER BY id").unwrap();
        st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?)))
            .unwrap()
            .map(Result::unwrap)
            .collect()
    }

    fn json_de(t: &Option<String>) -> serde_json::Value {
        serde_json::from_str(t.as_deref().unwrap()).unwrap()
    }

    #[test]
    fn editar_titulo_registra_so_o_titulo() {
        let (_d, mut con) = banco();
        let id = lancamento(&con, "Mercado");
        registrando(&mut con, "Teste", |tx, _| Ok(tx.execute("UPDATE records SET title = 'Feira' WHERE id = ?1", [id])?)).unwrap();
        let e = entradas(&con);
        assert_eq!(e.len(), 1);
        assert_eq!((e[0].0.as_str(), e[0].1.as_str(), e[0].2.as_str(), e[0].3.as_str()), ("Teste", "Editou", "records", "Feira"));
        assert_eq!(json_de(&e[0].4), json!({"title": "Mercado"}));
        assert_eq!(json_de(&e[0].5), json!({"title": "Feira"}));
    }

    #[test]
    fn criar_e_excluir() {
        let (_d, mut con) = banco();
        let id = registrando(&mut con, "Teste", |tx, _| {
            tx.execute("INSERT INTO records (datetime, value, title, category_name, category_type) VALUES (5, -2.5, 'Pão', 'Mercado', 0)", [])?;
            Ok(tx.last_insert_rowid())
        })
        .unwrap();
        registrando(&mut con, "Teste", |tx, _| Ok(tx.execute("DELETE FROM records WHERE id = ?1", [id])?)).unwrap();
        let e = entradas(&con);
        assert_eq!(e.len(), 2);
        assert_eq!((e[0].1.as_str(), e[0].3.as_str()), ("Criou", "Pão"));
        assert_eq!(e[0].4, None);
        assert_eq!(json_de(&e[0].5)["value"], json!(-2.5));
        assert_eq!((e[1].1.as_str(), e[1].3.as_str()), ("Excluiu", "Pão"));
        assert_eq!(json_de(&e[1].4)["title"], "Pão");
        assert_eq!(e[1].5, None);
    }

    #[test]
    fn vinte_e_uma_linhas_viram_contagem() {
        let (_d, mut con) = banco();
        for i in 0..21 {
            lancamento(&con, &format!("L{i}"));
        }
        registrando(&mut con, "Teste", |tx, _| Ok(tx.execute("UPDATE records SET value = -1.0", [])?)).unwrap();
        let e = entradas(&con);
        assert_eq!(e.len(), 1);
        assert_eq!((e[0].1.as_str(), e[0].3.as_str()), ("Editou", "21 itens"));
    }

    #[test]
    fn dinzo_snapshot_nao_entra() {
        let (_d, mut con) = banco();
        let id = lancamento(&con, "Mercado");
        registrando(&mut con, "Teste", |tx, _| Ok(tx.execute("UPDATE records SET dinzo_snapshot = '{\"x\":1}' WHERE id = ?1", [id])?)).unwrap();
        assert!(entradas(&con).is_empty());
    }

    #[test]
    fn erro_no_meio_nao_grava_nada() {
        let (_d, mut con) = banco();
        let id = lancamento(&con, "Mercado");
        let r: Result<(), Erro> = registrando(&mut con, "Teste", |tx, _| {
            tx.execute("UPDATE records SET title = 'Feira' WHERE id = ?1", [id])?;
            Err(Erro::Argumento("parou".into()))
        });
        assert!(r.is_err());
        assert!(entradas(&con).is_empty());
        let titulo: String = con.query_row("SELECT title FROM records WHERE id = ?1", [id], |r| r.get(0)).unwrap();
        assert_eq!(titulo, "Mercado");
    }

    #[test]
    fn etiquetas_entram_no_lancamento() {
        let (_d, mut con) = banco();
        let id = lancamento(&con, "Mercado");
        con.execute("INSERT INTO records_tags (record_id, tag_name) VALUES (?1, 'casa')", [id]).unwrap();
        registrando(&mut con, "Teste", |tx, _| {
            tx.execute("INSERT INTO records_tags (record_id, tag_name) VALUES (?1, 'viagem')", params![id])?;
            Ok(())
        })
        .unwrap();
        let e = entradas(&con);
        assert_eq!(e.len(), 1);
        assert_eq!((e[0].1.as_str(), e[0].2.as_str()), ("Editou", "records"));
        assert_eq!(json_de(&e[0].4), json!({"tags": "casa"}));
        assert_eq!(json_de(&e[0].5), json!({"tags": "casa, viagem"}));
    }

    #[test]
    fn gatilho_nao_registra_a_categoria() {
        let (_d, mut con) = banco();
        registrando(&mut con, "Teste", |tx, _| {
            tx.execute("INSERT INTO records (datetime, value, title, category_name, category_type) VALUES (5, -2.5, 'Pão', 'Mercado', 0)", [])?;
            Ok(())
        })
        .unwrap();
        let e = entradas(&con);
        assert_eq!(e.len(), 1, "{e:?}");
        assert_eq!(e[0].2, "records");
    }

    #[test]
    fn anotacao_e_sem_automatico() {
        let (_d, mut con) = banco();
        let id = lancamento(&con, "Mercado");
        con.execute("INSERT INTO records_tags (record_id, tag_name) VALUES (?1, 'casa')", [id]).unwrap();
        registrando(&mut con, "Teste", |tx, reg| {
            reg.sem_automatico();
            reg.anotar("Editou", "tags", "casa → lar");
            tx.execute("UPDATE records_tags SET tag_name = 'lar' WHERE tag_name = 'casa'", [])?;
            Ok(())
        })
        .unwrap();
        let e = entradas(&con);
        assert_eq!(e.len(), 1);
        assert_eq!((e[0].1.as_str(), e[0].2.as_str(), e[0].3.as_str()), ("Editou", "tags", "casa → lar"));
    }

    #[test]
    fn poda_tira_o_velho_mas_deixa_as_ultimas_500() {
        let (_d, con) = banco();
        let velho = 1_000i64;
        for i in 0..600 {
            con.execute("INSERT INTO change_log (at, device, action, target, title) VALUES (?1, 'x', 'Editou', 'records', 't')", [velho + i])
                .unwrap();
        }
        podar(&con, 400 * 24 * 60 * 60 * 1000).unwrap();
        let n: i64 = con.query_row("SELECT count(*) FROM change_log", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 500);
    }
}
