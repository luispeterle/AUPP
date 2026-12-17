//! A lista de compras do casal (`familia:compras`): os não comprados na ordem em que entraram, depois os comprados.

use chrono::Utc;
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::{Contexto, gravar, ler, novo_id};
use crate::bancos::Erro;

const CHAVE: &str = "familia:compras";

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Item {
    pub id: String,
    pub nome: String,
    pub comprado: bool,
    /// Quem pôs na lista.
    pub por: String,
    /// Quando entrou (ISO-8601, UTC).
    pub em: String,
}

/// Os não comprados pela entrada, depois os comprados da entrada mais nova para a mais velha.
pub fn listar(con: &Connection) -> Result<Vec<Item>, Erro> {
    let mut itens: Vec<Item> = ler(con, CHAVE)?;
    itens.sort_by(|a, b| match (a.comprado, b.comprado) {
        (false, false) => a.em.cmp(&b.em),
        (true, true) => b.em.cmp(&a.em),
        (comprado_a, _) => comprado_a.cmp(&b.comprado),
    });
    Ok(itens)
}

/// Os [n] primeiros não comprados e quantos não comprados há.
pub fn abertos(con: &Connection, n: usize) -> Result<(Vec<Item>, usize), Erro> {
    let abertos: Vec<Item> = listar(con)?.into_iter().filter(|i| !i.comprado).collect();
    let total = abertos.len();
    Ok((abertos.into_iter().take(n).collect(), total))
}

/// O id do item novo, ou o do que já está na lista com esse nome e não foi comprado.
pub fn adicionar(con: &Connection, ctx: &Contexto, nome: &str) -> Result<String, Erro> {
    let nome = nome.trim();
    if nome.is_empty() {
        return Err(Erro::Argumento("nome".into()));
    }
    let mut itens: Vec<Item> = ler(con, CHAVE)?;
    if let Some(i) = itens.iter().find(|i| !i.comprado && i.nome.to_lowercase() == nome.to_lowercase()) {
        return Ok(i.id.clone());
    }
    let id = novo_id();
    let em = Utc::now().format("%Y-%m-%dT%H:%M:%S%.6fZ").to_string();
    itens.push(Item {
        id: id.clone(),
        nome: nome.to_string(),
        comprado: false,
        por: ctx.usuario.clone(),
        em,
    });
    gravar(con, CHAVE, &itens)?;
    Ok(id)
}

fn mudar(con: &Connection, id: &str, f: impl FnOnce(&mut Vec<Item>, usize)) -> Result<(), Erro> {
    let mut itens: Vec<Item> = ler(con, CHAVE)?;
    let Some(i) = itens.iter().position(|i| i.id == id) else { return Err(Erro::NaoExiste(id.to_string())) };
    f(&mut itens, i);
    gravar(con, CHAVE, &itens)
}

pub fn marcar(con: &Connection, id: &str, comprado: bool) -> Result<(), Erro> {
    mudar(con, id, |itens, i| itens[i].comprado = comprado)
}

pub fn apagar(con: &Connection, id: &str) -> Result<(), Erro> {
    mudar(con, id, |itens, i| {
        itens.remove(i);
    })
}

/// Tira os comprados.
pub fn limpar(con: &Connection) -> Result<(), Erro> {
    let itens: Vec<Item> = ler(con, CHAVE)?;
    gravar(con, CHAVE, &itens.into_iter().filter(|i| !i.comprado).collect::<Vec<_>>())
}

/// `compras.*`: a resposta e se gravou.
pub fn chamar(con: &Connection, ctx: &Contexto, m: &str, a: &Value) -> Result<(Value, bool), Erro> {
    let id = || a["id"].as_str().unwrap_or("").to_string();
    match m {
        "compras.listar" => Ok((json!({"itens": listar(con)?}), false)),
        "compras.adicionar" => Ok((json!({"id": adicionar(con, ctx, a["nome"].as_str().unwrap_or(""))?}), true)),
        "compras.marcar" => marcar(con, &id(), a["comprado"].as_bool().unwrap_or(true)).map(|_| (Value::Null, true)),
        "compras.apagar" => apagar(con, &id()).map(|_| (Value::Null, true)),
        "compras.limpar" => limpar(con).map(|_| (Value::Null, true)),
        _ => Err(Erro::NaoExiste(m.to_string())),
    }
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::familia::teste::{banco, ctx};

    fn nomes(con: &Connection) -> Vec<(String, bool)> {
        listar(con).unwrap().into_iter().map(|i| (i.nome, i.comprado)).collect()
    }

    #[test]
    fn adicionar_listar_na_ordem() {
        let con = banco();
        let leite = adicionar(&con, &ctx("ana"), "Leite").unwrap();
        adicionar(&con, &ctx("ana"), "Pão").unwrap();
        marcar(&con, &leite, true).unwrap();
        assert_eq!(nomes(&con), [("Pão".to_string(), false), ("Leite".to_string(), true)]);
    }

    #[test]
    fn nome_repetido_nao_duplica() {
        let con = banco();
        let a = adicionar(&con, &ctx("ana"), "Café").unwrap();
        let b = adicionar(&con, &ctx("bia"), " café ").unwrap();
        assert_eq!(a, b);
        assert_eq!(listar(&con).unwrap().len(), 1);
    }

    #[test]
    fn nome_vazio_e_erro() {
        let con = banco();
        assert_eq!(adicionar(&con, &ctx("ana"), "  ").unwrap_err().codigo(), "argumento");
    }

    #[test]
    fn limpar_tira_so_os_comprados() {
        let con = banco();
        let a = adicionar(&con, &ctx("ana"), "Arroz").unwrap();
        adicionar(&con, &ctx("ana"), "Feijão").unwrap();
        marcar(&con, &a, true).unwrap();
        limpar(&con).unwrap();
        assert_eq!(nomes(&con), [("Feijão".to_string(), false)]);
    }

    #[test]
    fn id_desconhecido_nao_existe() {
        let con = banco();
        assert_eq!(marcar(&con, "nada", true).unwrap_err().codigo(), "nao_existe");
        assert_eq!(apagar(&con, "nada").unwrap_err().codigo(), "nao_existe");
    }

    #[test]
    fn os_primeiros_abertos_para_o_inicio() {
        let con = banco();
        for n in ["a", "b", "c", "d", "e", "f", "g"] {
            adicionar(&con, &ctx("ana"), n).unwrap();
        }
        let (itens, abertas) = abertos(&con, 5).unwrap();
        assert_eq!(itens.iter().map(|i| i.nome.as_str()).collect::<Vec<_>>(), ["a", "b", "c", "d", "e"]);
        assert_eq!(abertas, 7);
    }
}
