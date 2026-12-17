//! As listas de compras do casal (`familia:compras`, os nomes em `familia:compras:listas`). O Mercado é a lista de
//! sempre (a do Início, não sai); as outras o casal cria. Em cada uma, os não comprados na ordem em que entraram,
//! depois os comprados.

use chrono::Utc;
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::{Contexto, gravar, ler, novo_id};
use crate::bancos::Erro;

const CHAVE: &str = "familia:compras";
const LISTAS: &str = "familia:compras:listas";

/// A lista de sempre: a do Início, e a de todo item de antes das listas.
pub const MERCADO: &str = "mercado";

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Item {
    pub id: String,
    pub nome: String,
    pub comprado: bool,
    /// Quem pôs na lista.
    pub por: String,
    /// Quando entrou (ISO-8601, UTC).
    pub em: String,
    /// A lista; sem ela, o Mercado.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lista: Option<String>,
}

impl Item {
    fn de(&self, lista: &str) -> bool {
        self.lista.as_deref().unwrap_or(MERCADO) == lista
    }
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Lista {
    pub id: String,
    pub nome: String,
}

/// As listas, o Mercado primeiro.
fn listas(con: &Connection) -> Result<Vec<Lista>, Erro> {
    let mut v: Vec<Lista> = ler(con, LISTAS)?;
    if !v.iter().any(|l| l.id == MERCADO) {
        v.insert(0, Lista { id: MERCADO.into(), nome: "Mercado".into() });
    }
    Ok(v)
}

fn existe(con: &Connection, lista: &str) -> Result<(), Erro> {
    if listas(con)?.iter().any(|l| l.id == lista) { Ok(()) } else { Err(Erro::NaoExiste(format!("lista {lista}"))) }
}

fn nome_limpo(nome: &str) -> Result<&str, Erro> {
    let nome = nome.trim();
    if nome.is_empty() { Err(Erro::Argumento("nome".into())) } else { Ok(nome) }
}

/// As listas para as abas, com quantos itens não comprados cada uma tem.
pub fn listas_json(con: &Connection) -> Result<Value, Erro> {
    let itens: Vec<Item> = ler(con, CHAVE)?;
    Ok(listas(con)?
        .into_iter()
        .map(|l| {
            let abertos = itens.iter().filter(|i| !i.comprado && i.de(&l.id)).count();
            json!({"id": l.id, "nome": l.nome, "abertos": abertos})
        })
        .collect())
}

/// A lista nova, ou a que já tem esse nome.
pub fn nova_lista(con: &Connection, nome: &str) -> Result<String, Erro> {
    let nome = nome_limpo(nome)?;
    let mut v = listas(con)?;
    if let Some(l) = v.iter().find(|l| l.nome.to_lowercase() == nome.to_lowercase()) {
        return Ok(l.id.clone());
    }
    let id = novo_id();
    v.push(Lista { id: id.clone(), nome: nome.to_string() });
    gravar(con, LISTAS, &v)?;
    Ok(id)
}

pub fn renomear_lista(con: &Connection, id: &str, nome: &str) -> Result<(), Erro> {
    let nome = nome_limpo(nome)?;
    let mut v = listas(con)?;
    if v.iter().any(|l| l.id != id && l.nome.to_lowercase() == nome.to_lowercase()) {
        return Err(Erro::JaExiste(nome.to_string()));
    }
    let Some(l) = v.iter_mut().find(|l| l.id == id) else { return Err(Erro::NaoExiste(format!("lista {id}"))) };
    l.nome = nome.to_string();
    gravar(con, LISTAS, &v)
}

/// Apaga a lista e os itens dela. O Mercado fica.
pub fn apagar_lista(con: &Connection, id: &str) -> Result<(), Erro> {
    if id == MERCADO {
        return Err(Erro::Negado);
    }
    existe(con, id)?;
    let v: Vec<Lista> = listas(con)?.into_iter().filter(|l| l.id != id).collect();
    gravar(con, LISTAS, &v)?;
    let itens: Vec<Item> = ler(con, CHAVE)?;
    gravar(con, CHAVE, &itens.into_iter().filter(|i| !i.de(id)).collect::<Vec<_>>())
}

/// Os itens de [lista]: os não comprados pela entrada, depois os comprados da entrada mais nova para a mais velha.
pub fn listar(con: &Connection, lista: &str) -> Result<Vec<Item>, Erro> {
    let mut itens: Vec<Item> = ler::<Vec<Item>>(con, CHAVE)?.into_iter().filter(|i| i.de(lista)).collect();
    itens.sort_by(|a, b| match (a.comprado, b.comprado) {
        (false, false) => a.em.cmp(&b.em),
        (true, true) => b.em.cmp(&a.em),
        (comprado_a, _) => comprado_a.cmp(&b.comprado),
    });
    Ok(itens)
}

/// O Mercado no Início: as [n] primeiras na ordem da lista, a marcada riscada no mesmo lugar até limpar, e quantas
/// ficaram de fora.
pub fn do_inicio(con: &Connection, n: usize) -> Result<(Vec<Item>, usize), Erro> {
    let mut itens = listar(con, MERCADO)?;
    itens.sort_by(|a, b| a.em.cmp(&b.em));
    let fora = itens.len().saturating_sub(n);
    itens.truncate(n);
    Ok((itens, fora))
}

/// O id do item novo em [lista], ou o do que já está nela com esse nome e não foi comprado.
pub fn adicionar(con: &Connection, ctx: &Contexto, nome: &str, lista: &str) -> Result<String, Erro> {
    let nome = nome_limpo(nome)?;
    existe(con, lista)?;
    let mut itens: Vec<Item> = ler(con, CHAVE)?;
    if let Some(i) = itens.iter().find(|i| i.de(lista) && !i.comprado && i.nome.to_lowercase() == nome.to_lowercase()) {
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
        lista: (lista != MERCADO).then(|| lista.to_string()),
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

/// Passa o item para [lista].
pub fn mover(con: &Connection, id: &str, lista: &str) -> Result<(), Erro> {
    existe(con, lista)?;
    mudar(con, id, |itens, i| itens[i].lista = (lista != MERCADO).then(|| lista.to_string()))
}

/// Tira os comprados de [lista].
pub fn limpar(con: &Connection, lista: &str) -> Result<(), Erro> {
    let itens: Vec<Item> = ler(con, CHAVE)?;
    gravar(con, CHAVE, &itens.into_iter().filter(|i| !(i.comprado && i.de(lista))).collect::<Vec<_>>())
}

/// `compras.*`: a resposta e se gravou. Sem `lista`, o Mercado.
pub fn chamar(con: &Connection, ctx: &Contexto, m: &str, a: &Value) -> Result<(Value, bool), Erro> {
    let texto = |k: &str| a[k].as_str().unwrap_or("").to_string();
    let id = || texto("id");
    let lista = || a["lista"].as_str().unwrap_or(MERCADO).to_string();
    match m {
        "compras.listar" => Ok((json!({"itens": listar(con, &lista())?, "listas": listas_json(con)?}), false)),
        "compras.adicionar" => Ok((json!({"id": adicionar(con, ctx, &texto("nome"), &lista())?}), true)),
        "compras.marcar" => marcar(con, &id(), a["comprado"].as_bool().unwrap_or(true)).map(|_| (Value::Null, true)),
        "compras.apagar" => apagar(con, &id()).map(|_| (Value::Null, true)),
        "compras.mover" => mover(con, &id(), &lista()).map(|_| (Value::Null, true)),
        "compras.limpar" => limpar(con, &lista()).map(|_| (Value::Null, true)),
        "compras.nova_lista" => Ok((json!({"id": nova_lista(con, &texto("nome"))?}), true)),
        "compras.renomear_lista" => renomear_lista(con, &id(), &texto("nome")).map(|_| (Value::Null, true)),
        "compras.apagar_lista" => apagar_lista(con, &id()).map(|_| (Value::Null, true)),
        _ => Err(Erro::NaoExiste(m.to_string())),
    }
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::familia::teste::{banco, ctx};

    fn nomes(con: &Connection) -> Vec<(String, bool)> {
        listar(con, MERCADO).unwrap().into_iter().map(|i| (i.nome, i.comprado)).collect()
    }

    #[test]
    fn adicionar_listar_na_ordem() {
        let con = banco();
        let leite = adicionar(&con, &ctx("ana"), "Leite", MERCADO).unwrap();
        adicionar(&con, &ctx("ana"), "Pão", MERCADO).unwrap();
        marcar(&con, &leite, true).unwrap();
        assert_eq!(nomes(&con), [("Pão".to_string(), false), ("Leite".to_string(), true)]);
    }

    #[test]
    fn nome_repetido_nao_duplica() {
        let con = banco();
        let a = adicionar(&con, &ctx("ana"), "Café", MERCADO).unwrap();
        let b = adicionar(&con, &ctx("bia"), " café ", MERCADO).unwrap();
        assert_eq!(a, b);
        assert_eq!(listar(&con, MERCADO).unwrap().len(), 1);
    }

    #[test]
    fn nome_vazio_e_erro() {
        let con = banco();
        assert_eq!(adicionar(&con, &ctx("ana"), "  ", MERCADO).unwrap_err().codigo(), "argumento");
    }

    #[test]
    fn limpar_tira_so_os_comprados() {
        let con = banco();
        let a = adicionar(&con, &ctx("ana"), "Arroz", MERCADO).unwrap();
        adicionar(&con, &ctx("ana"), "Feijão", MERCADO).unwrap();
        marcar(&con, &a, true).unwrap();
        limpar(&con, MERCADO).unwrap();
        assert_eq!(nomes(&con), [("Feijão".to_string(), false)]);
    }

    #[test]
    fn id_desconhecido_nao_existe() {
        let con = banco();
        assert_eq!(marcar(&con, "nada", true).unwrap_err().codigo(), "nao_existe");
        assert_eq!(apagar(&con, "nada").unwrap_err().codigo(), "nao_existe");
    }

    #[test]
    fn os_primeiros_para_o_inicio() {
        let con = banco();
        for n in ["a", "b", "c", "d", "e", "f", "g"] {
            adicionar(&con, &ctx("ana"), n, MERCADO).unwrap();
        }
        let (itens, fora) = do_inicio(&con, 5).unwrap();
        assert_eq!(itens.iter().map(|i| i.nome.as_str()).collect::<Vec<_>>(), ["a", "b", "c", "d", "e"]);
        assert_eq!(fora, 2);
    }

    #[test]
    fn inicio_mostra_a_marcada_riscada_no_mesmo_lugar() {
        let con = banco();
        for n in ["a", "b", "c"] {
            adicionar(&con, &ctx("ana"), n, MERCADO).unwrap();
        }
        let b = listar(&con, MERCADO).unwrap()[1].id.clone();
        marcar(&con, &b, true).unwrap();
        let nomes = |n| {
            let (itens, fora) = do_inicio(&con, n).unwrap();
            (itens.into_iter().map(|i| (i.nome, i.comprado)).collect::<Vec<_>>(), fora)
        };
        let s = |n: &str, c| (n.to_string(), c);
        assert_eq!(nomes(5), (vec![s("a", false), s("b", true), s("c", false)], 0));
        assert_eq!(nomes(2), (vec![s("a", false), s("b", true)], 1));
    }

    #[test]
    fn lista_ilegivel_da_erro_e_nao_e_apagada() {
        let con = banco();
        con.execute("INSERT INTO space_prefs (key, value) VALUES (?1, 'estragado')", [CHAVE]).unwrap();
        assert!(adicionar(&con, &ctx("ana"), "Leite", MERCADO).is_err());
        let v: String = con.query_row("SELECT value FROM space_prefs WHERE key = ?1", [CHAVE], |r| r.get(0)).unwrap();
        assert_eq!(v, "estragado");
    }

    #[test]
    fn itens_de_antes_sao_do_mercado() {
        let con = banco();
        gravar(&con, CHAVE, &json!([{"id": "a", "nome": "Leite", "comprado": false, "por": "ana", "em": "2027-01-01T00:00:00Z"}])).unwrap();
        assert_eq!(nomes(&con), [("Leite".to_string(), false)]);
    }

    #[test]
    fn cada_lista_com_os_seus_itens() {
        let con = banco();
        let farmacia = nova_lista(&con, "Farmácia").unwrap();
        adicionar(&con, &ctx("ana"), "Leite", MERCADO).unwrap();
        let a = adicionar(&con, &ctx("ana"), "Sabão", MERCADO).unwrap();
        let b = adicionar(&con, &ctx("ana"), "Sabão", &farmacia).unwrap();
        assert_ne!(a, b);
        adicionar(&con, &ctx("ana"), "Dipirona", &farmacia).unwrap();
        let da = |l: &str| listar(&con, l).unwrap().into_iter().map(|i| i.nome).collect::<Vec<_>>();
        assert_eq!(da(MERCADO), ["Leite", "Sabão"]);
        assert_eq!(da(&farmacia), ["Sabão", "Dipirona"]);
        // O Início é só o Mercado.
        assert_eq!(do_inicio(&con, 5).unwrap().0.len(), 2);
        let l = listas_json(&con).unwrap();
        assert_eq!(l, json!([{"id": MERCADO, "nome": "Mercado", "abertos": 2}, {"id": farmacia, "nome": "Farmácia", "abertos": 2}]));
    }

    #[test]
    fn limpar_e_so_da_lista_aberta() {
        let con = banco();
        let casa = nova_lista(&con, "Casa").unwrap();
        let a = adicionar(&con, &ctx("ana"), "Arroz", MERCADO).unwrap();
        let b = adicionar(&con, &ctx("ana"), "Lâmpada", &casa).unwrap();
        marcar(&con, &a, true).unwrap();
        marcar(&con, &b, true).unwrap();
        limpar(&con, &casa).unwrap();
        assert_eq!(nomes(&con), [("Arroz".to_string(), true)]);
        assert!(listar(&con, &casa).unwrap().is_empty());
    }

    #[test]
    fn mover_para_outra_lista() {
        let con = banco();
        let farmacia = nova_lista(&con, "Farmácia").unwrap();
        let a = adicionar(&con, &ctx("ana"), "Dipirona", MERCADO).unwrap();
        mover(&con, &a, &farmacia).unwrap();
        assert!(nomes(&con).is_empty());
        assert_eq!(listar(&con, &farmacia).unwrap().len(), 1);
        mover(&con, &a, MERCADO).unwrap();
        assert_eq!(nomes(&con).len(), 1);
        assert_eq!(mover(&con, &a, "nada").unwrap_err().codigo(), "nao_existe");
    }

    #[test]
    fn lista_nova_renomeia_e_apaga_com_os_itens() {
        let con = banco();
        assert_eq!(nova_lista(&con, " ").unwrap_err().codigo(), "argumento");
        let a = nova_lista(&con, "Presentes").unwrap();
        assert_eq!(nova_lista(&con, " presentes ").unwrap(), a);
        assert_eq!(renomear_lista(&con, &a, "Mercado").unwrap_err().codigo(), "ja_existe");
        renomear_lista(&con, &a, "Natal").unwrap();
        renomear_lista(&con, MERCADO, "Feira").unwrap();
        adicionar(&con, &ctx("ana"), "Livro", &a).unwrap();
        adicionar(&con, &ctx("ana"), "Pão", MERCADO).unwrap();
        assert_eq!(apagar_lista(&con, MERCADO).unwrap_err().codigo(), "negado");
        apagar_lista(&con, &a).unwrap();
        assert_eq!(listas_json(&con).unwrap(), json!([{"id": MERCADO, "nome": "Feira", "abertos": 1}]));
        assert_eq!(adicionar(&con, &ctx("ana"), "Livro", &a).unwrap_err().codigo(), "nao_existe");
        let todos: Vec<Item> = ler(&con, CHAVE).unwrap();
        assert_eq!(todos.len(), 1);
    }
}
