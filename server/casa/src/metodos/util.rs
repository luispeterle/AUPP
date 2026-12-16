//! O que todos os métodos usam: ler os argumentos, transformar linhas em JSON, gravar um mapa.

use rusqlite::types::{Value as Sql, ValueRef};
use rusqlite::{Connection, Params, Row};
use serde_json::{Map, Value};

use crate::bancos::Erro;

/// Um valor do JSON para o SQLite, como o sqflite grava.
pub fn sql(v: &Value) -> Sql {
    match v {
        Value::Null => Sql::Null,
        Value::Bool(b) => Sql::Integer(*b as i64),
        Value::Number(n) => n.as_i64().map(Sql::Integer).unwrap_or_else(|| Sql::Real(n.as_f64().unwrap_or(0.0))),
        Value::String(s) => Sql::Text(s.clone()),
        outro => Sql::Text(outro.to_string()),
    }
}

/// Uma coluna do SQLite para o JSON.
pub fn json(v: ValueRef<'_>) -> Value {
    match v {
        ValueRef::Null | ValueRef::Blob(_) => Value::Null,
        ValueRef::Integer(i) => i.into(),
        ValueRef::Real(f) => serde_json::Number::from_f64(f).map(Value::Number).unwrap_or(Value::Null),
        ValueRef::Text(t) => String::from_utf8_lossy(t).into_owned().into(),
    }
}

fn mapa(linha: &Row<'_>, nomes: &[String]) -> rusqlite::Result<Value> {
    let mut m = Map::new();
    for (i, nome) in nomes.iter().enumerate() {
        // Como o sqflite: a coluna repetida numa junção fica com o último valor.
        m.insert(nome.clone(), json(linha.get_ref(i)?));
    }
    Ok(Value::Object(m))
}

/// As linhas da consulta, cada uma um mapa coluna → valor (o que o `rawQuery` do Dart devolve).
pub fn linhas(con: &Connection, sql: &str, p: impl Params) -> Result<Value, Erro> {
    let mut st = con.prepare_cached(sql)?;
    let nomes: Vec<String> = st.column_names().into_iter().map(str::to_string).collect();
    let mut rows = st.query(p)?;
    let mut lista = Vec::new();
    while let Some(l) = rows.next()? {
        lista.push(mapa(l, &nomes)?);
    }
    Ok(Value::Array(lista))
}

/// A primeira linha, ou nulo.
pub fn linha(con: &Connection, sql: &str, p: impl Params) -> Result<Value, Erro> {
    Ok(match linhas(con, sql, p)? {
        Value::Array(mut l) if !l.is_empty() => l.swap_remove(0),
        _ => Value::Null,
    })
}

/// `INSERT INTO tabela` com as chaves do mapa (o `db.insert` do sqflite). Devolve o rowid.
pub fn inserir(con: &Connection, tabela: &str, m: &Map<String, Value>, ou: &str) -> Result<i64, Erro> {
    let cols: Vec<&String> = m.keys().collect();
    let marcas = vec!["?"; cols.len()].join(", ");
    let nomes = cols.iter().map(|c| c.as_str()).collect::<Vec<_>>().join(", ");
    let valores: Vec<Sql> = m.values().map(sql).collect();
    con.execute(&format!("INSERT {ou} INTO {tabela} ({nomes}) VALUES ({marcas})"), rusqlite::params_from_iter(valores))?;
    Ok(con.last_insert_rowid())
}

/// `UPDATE tabela SET` as chaves do mapa `WHERE onde` (o `db.update` do sqflite). Devolve quantas mudaram.
pub fn atualizar(con: &Connection, tabela: &str, m: &Map<String, Value>, onde: &str, args: &[Sql]) -> Result<usize, Erro> {
    let sets = m.keys().map(|c| format!("{c} = ?")).collect::<Vec<_>>().join(", ");
    let valores: Vec<Sql> = m.values().map(sql).chain(args.iter().cloned()).collect();
    Ok(con.execute(&format!("UPDATE {tabela} SET {sets} WHERE {onde}"), rusqlite::params_from_iter(valores))?)
}

/// O argumento [k], que o app sempre manda.
pub fn arg<'a>(a: &'a Value, k: &str) -> Result<&'a Value, Erro> {
    a.get(k).ok_or_else(|| Erro::Argumento(format!("falta o argumento {k}")))
}

pub fn objeto<'a>(a: &'a Value, k: &str) -> Result<&'a Map<String, Value>, Erro> {
    arg(a, k)?.as_object().ok_or_else(|| Erro::Argumento(format!("{k}: esperava um objeto")))
}

pub fn inteiro(a: &Value, k: &str) -> Result<i64, Erro> {
    arg(a, k)?.as_i64().ok_or_else(|| Erro::Argumento(format!("{k}: esperava um número inteiro")))
}

pub fn lista<'a>(a: &'a Value, k: &str) -> Result<&'a Vec<Value>, Erro> {
    arg(a, k)?.as_array().ok_or_else(|| Erro::Argumento(format!("{k}: esperava uma lista")))
}
