//! As listas de compras do casal (`familia:compras`, os nomes em `familia:compras:listas`). O Mercado é a lista de
//! sempre (a do Início, não sai); as outras o casal cria. Em cada uma, os itens na ordem em que entraram ou em que
//! alguém os pôs ([ordenar]); marcar não muda o lugar. Uma lista pode ser só de uma pessoa: todos veem, com o emoji dela na aba, e só ela mexe
//! (a trava é da tela; o servidor só não deixa outro mudar de quem ela é).

use chrono::Utc;
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::perfil::{self, Perfis};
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
    /// Quanto custa, quando alguém disse.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub valor: Option<f64>,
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
    /// De quem é, quando é só de uma pessoa.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dona: Option<String>,
}

/// As listas, o Mercado primeiro.
fn listas(con: &Connection) -> Result<Vec<Lista>, Erro> {
    let mut v: Vec<Lista> = ler(con, LISTAS)?;
    if !v.iter().any(|l| l.id == MERCADO) {
        v.insert(
            0,
            Lista {
                id: MERCADO.into(),
                nome: "Mercado".into(),
                dona: None,
            },
        );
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

/// Onde a lista fica nas abas de quem pede: o Mercado, as de todos, as dele, as dos outros.
fn grupo(ctx: &Contexto, l: &Lista) -> u8 {
    match l.dona.as_deref() {
        _ if l.id == MERCADO => 0,
        None => 1,
        Some(d) if d == ctx.usuario => 2,
        Some(_) => 3,
    }
}

/// As listas para as abas, por [grupo] e, dentro dele, na ordem guardada; com quantos itens não comprados cada uma
/// tem; a de uma pessoa só, com o perfil dela (`dona`) e `travada` para os outros.
pub fn listas_json(con: &Connection, ctx: &Contexto, perfis: &Perfis) -> Result<Value, Erro> {
    let itens: Vec<Item> = ler(con, CHAVE)?;
    let mut v = listas(con)?;
    v.sort_by_key(|l| grupo(ctx, l));
    Ok(v.into_iter()
        .map(|l| {
            let abertos = itens.iter().filter(|i| !i.comprado && i.de(&l.id)).count();
            let mut v = json!({"id": l.id, "nome": l.nome, "abertos": abertos, "grupo": grupo(ctx, &l)});
            if let Some(dona) = &l.dona {
                v["dona"] = perfil::pessoa_json(perfis, ctx, dona);
                v["travada"] = json!(*dona != ctx.usuario);
            }
            v
        })
        .collect())
}

/// O dono que [so_minha] pede para a lista: o Mercado é de todos; a de outra pessoa ninguém muda.
fn dona(ctx: &Contexto, id: &str, atual: Option<&str>, so_minha: bool) -> Result<Option<String>, Erro> {
    if atual.is_some_and(|d| d != ctx.usuario) {
        return Err(Erro::Negado);
    }
    if !so_minha {
        return Ok(None);
    }
    if id == MERCADO { Err(Erro::Negado) } else { Ok(Some(ctx.usuario.clone())) }
}

/// A lista nova (só de quem pede, com [so_minha]), ou a que já tem esse nome.
pub fn nova_lista(con: &Connection, ctx: &Contexto, nome: &str, so_minha: bool) -> Result<String, Erro> {
    let nome = nome_limpo(nome)?;
    let mut v = listas(con)?;
    if let Some(l) = v.iter().find(|l| l.nome.to_lowercase() == nome.to_lowercase()) {
        return Ok(l.id.clone());
    }
    let id = novo_id();
    v.push(Lista {
        id: id.clone(),
        nome: nome.to_string(),
        dona: dona(ctx, &id, None, so_minha)?,
    });
    gravar(con, LISTAS, &v)?;
    Ok(id)
}

/// Muda o nome e, com [so_minha], se é só de quem pede.
pub fn renomear_lista(con: &Connection, ctx: &Contexto, id: &str, nome: &str, so_minha: Option<bool>) -> Result<(), Erro> {
    let nome = nome_limpo(nome)?;
    let mut v = listas(con)?;
    if v.iter().any(|l| l.id != id && l.nome.to_lowercase() == nome.to_lowercase()) {
        return Err(Erro::JaExiste(nome.to_string()));
    }
    let Some(l) = v.iter_mut().find(|l| l.id == id) else { return Err(Erro::NaoExiste(format!("lista {id}"))) };
    if let Some(so_minha) = so_minha {
        l.dona = dona(ctx, id, l.dona.as_deref(), so_minha)?;
    }
    l.nome = nome.to_string();
    gravar(con, LISTAS, &v)
}

/// Põe as listas de [ids] nessa ordem, nos lugares delas. O Mercado e as dos outros não saem do lugar.
pub fn ordenar_listas(con: &Connection, ctx: &Contexto, ids: &[String]) -> Result<(), Erro> {
    let mut v = listas(con)?;
    if v.iter().any(|l| ids.contains(&l.id) && matches!(grupo(ctx, l), 0 | 3)) {
        return Err(Erro::Negado);
    }
    reordenar(&mut v, |l| ids.contains(&l.id), |l| &l.id, ids);
    gravar(con, LISTAS, &v)
}

/// Põe os de [v] que [entra] aceita na ordem de [ids], nos lugares deles; os que não vieram em [ids] ficam depois, na
/// ordem em que estavam.
fn reordenar<T: Clone>(v: &mut [T], entra: impl Fn(&T) -> bool, id: impl for<'a> Fn(&'a T) -> &'a str, ids: &[String]) {
    let lugares: Vec<usize> = (0..v.len()).filter(|&i| entra(&v[i])).collect();
    let mut escolhidos: Vec<T> = lugares.iter().map(|&i| v[i].clone()).collect();
    escolhidos.sort_by_key(|x| ids.iter().position(|i| i == id(x)).unwrap_or(usize::MAX));
    for (lugar, x) in lugares.into_iter().zip(escolhidos) {
        v[lugar] = x;
    }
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

/// Os itens de [lista], na ordem guardada.
pub fn listar(con: &Connection, lista: &str) -> Result<Vec<Item>, Erro> {
    Ok(ler::<Vec<Item>>(con, CHAVE)?.into_iter().filter(|i| i.de(lista)).collect())
}

/// A soma dos valores dos itens (`todos`) e a dos que faltam comprar (`falta`); sem nenhum valor, `null`.
pub fn total_json(itens: &[Item]) -> Value {
    let com: Vec<(f64, bool)> = itens.iter().filter_map(|i| i.valor.map(|v| (v, i.comprado))).collect();
    if com.is_empty() {
        return Value::Null;
    }
    let todos: f64 = com.iter().map(|(v, _)| v).sum();
    let falta: f64 = com.iter().filter(|(_, c)| !c).map(|(v, _)| v).sum();
    json!({"todos": todos, "falta": falta})
}

/// O Mercado no Início: as [n] primeiras na ordem da lista, a marcada riscada no mesmo lugar até limpar, e quantas
/// ficaram de fora.
pub fn do_inicio(con: &Connection, n: usize) -> Result<(Vec<Item>, usize), Erro> {
    let mut itens = listar(con, MERCADO)?;
    let fora = itens.len().saturating_sub(n);
    itens.truncate(n);
    Ok((itens, fora))
}

/// Um valor que dá para somar; zero é sem valor.
fn valor_limpo(valor: Option<f64>) -> Result<Option<f64>, Erro> {
    match valor {
        Some(v) if !v.is_finite() || v < 0.0 => Err(Erro::Argumento("valor".into())),
        Some(0.0) => Ok(None),
        v => Ok(v),
    }
}

/// O id do item novo em [lista], ou o do que já está nela com esse nome e não foi comprado (com o [valor], se veio
/// um).
pub fn adicionar(con: &Connection, ctx: &Contexto, nome: &str, valor: Option<f64>, lista: &str) -> Result<String, Erro> {
    let nome = nome_limpo(nome)?;
    let valor = valor_limpo(valor)?;
    existe(con, lista)?;
    let mut itens: Vec<Item> = ler(con, CHAVE)?;
    if let Some(i) = itens.iter_mut().find(|i| i.de(lista) && !i.comprado && i.nome.to_lowercase() == nome.to_lowercase()) {
        let id = i.id.clone();
        if valor.is_some() && i.valor != valor {
            i.valor = valor;
            gravar(con, CHAVE, &itens)?;
        }
        return Ok(id);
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
        valor,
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

/// Muda o nome e, se veio, o valor do item (`Some(None)` tira).
pub fn editar(con: &Connection, id: &str, nome: &str, valor: Option<Option<f64>>) -> Result<(), Erro> {
    let nome = nome_limpo(nome)?.to_string();
    let valor = valor.map(valor_limpo).transpose()?;
    mudar(con, id, |itens, i| {
        itens[i].nome = nome;
        if let Some(valor) = valor {
            itens[i].valor = valor;
        }
    })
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

/// Põe os itens de [lista] na ordem de [ids]; os que não vieram (entraram nesse meio-tempo) ficam depois, na ordem
/// em que estavam. Os itens das outras listas não saem do lugar.
pub fn ordenar(con: &Connection, lista: &str, ids: &[String]) -> Result<(), Erro> {
    existe(con, lista)?;
    let mut itens: Vec<Item> = ler(con, CHAVE)?;
    reordenar(&mut itens, |i| i.de(lista), |i| &i.id, ids);
    gravar(con, CHAVE, &itens)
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
    let valor = || a["valor"].as_f64();
    let ids = || -> Vec<String> { a["ids"].as_array().into_iter().flatten().filter_map(|v| v.as_str().map(str::to_string)).collect() };
    match m {
        "compras.listar" => {
            let perfis = perfil::perfis(con)?;
            let listas = listas_json(con, ctx, &perfis)?;
            let itens = listar(con, &lista())?;
            let total = total_json(&itens);
            Ok((json!({"itens": itens, "listas": listas, "total": total, "eu": perfil::pessoa_json(&perfis, ctx, &ctx.usuario)}), false))
        }
        "compras.adicionar" => Ok((json!({"id": adicionar(con, ctx, &texto("nome"), valor(), &lista())?}), true)),
        "compras.marcar" => marcar(con, &id(), a["comprado"].as_bool().unwrap_or(true)).map(|_| (Value::Null, true)),
        "compras.editar" => editar(con, &id(), &texto("nome"), a.get("valor").map(Value::as_f64)).map(|_| (Value::Null, true)),
        "compras.ordenar" => ordenar(con, &lista(), &ids()).map(|_| (Value::Null, true)),
        "compras.ordenar_listas" => ordenar_listas(con, ctx, &ids()).map(|_| (Value::Null, true)),
        "compras.apagar" => apagar(con, &id()).map(|_| (Value::Null, true)),
        "compras.mover" => mover(con, &id(), &lista()).map(|_| (Value::Null, true)),
        "compras.limpar" => limpar(con, &lista()).map(|_| (Value::Null, true)),
        "compras.nova_lista" => Ok((json!({"id": nova_lista(con, ctx, &texto("nome"), a["so_minha"].as_bool().unwrap_or(false))?}), true)),
        "compras.renomear_lista" => renomear_lista(con, ctx, &id(), &texto("nome"), a["so_minha"].as_bool()).map(|_| (Value::Null, true)),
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
    fn marcar_nao_muda_o_lugar() {
        let con = banco();
        let leite = adicionar(&con, &ctx("ana"), "Leite", None, MERCADO).unwrap();
        adicionar(&con, &ctx("ana"), "Pão", None, MERCADO).unwrap();
        marcar(&con, &leite, true).unwrap();
        assert_eq!(nomes(&con), [("Leite".to_string(), true), ("Pão".to_string(), false)]);
    }

    #[test]
    fn ordenar_so_mexe_na_lista_e_quem_faltou_fica_no_fim() {
        let con = banco();
        let casa = nova_lista(&con, &ctx("ana"), "Casa", false).unwrap();
        let a = adicionar(&con, &ctx("ana"), "a", None, MERCADO).unwrap();
        adicionar(&con, &ctx("ana"), "x", None, &casa).unwrap();
        let b = adicionar(&con, &ctx("ana"), "b", None, MERCADO).unwrap();
        adicionar(&con, &ctx("ana"), "y", None, &casa).unwrap();
        let c = adicionar(&con, &ctx("ana"), "c", None, MERCADO).unwrap();
        adicionar(&con, &ctx("ana"), "d", None, MERCADO).unwrap();
        ordenar(&con, MERCADO, &[c, a, "sumiu".into(), b]).unwrap();
        let da = |l: &str| listar(&con, l).unwrap().into_iter().map(|i| i.nome).collect::<Vec<_>>();
        assert_eq!(da(MERCADO), ["c", "a", "b", "d"]);
        assert_eq!(da(&casa), ["x", "y"]);
        assert_eq!(do_inicio(&con, 2).unwrap().0.iter().map(|i| i.nome.as_str()).collect::<Vec<_>>(), ["c", "a"]);
        assert_eq!(ordenar(&con, "nada", &[]).unwrap_err().codigo(), "nao_existe");
    }

    #[test]
    fn nome_repetido_nao_duplica() {
        let con = banco();
        let a = adicionar(&con, &ctx("ana"), "Café", None, MERCADO).unwrap();
        let b = adicionar(&con, &ctx("bia"), " café ", None, MERCADO).unwrap();
        assert_eq!(a, b);
        assert_eq!(listar(&con, MERCADO).unwrap().len(), 1);
    }

    #[test]
    fn nome_vazio_e_erro() {
        let con = banco();
        assert_eq!(adicionar(&con, &ctx("ana"), "  ", None, MERCADO).unwrap_err().codigo(), "argumento");
    }

    #[test]
    fn limpar_tira_so_os_comprados() {
        let con = banco();
        let a = adicionar(&con, &ctx("ana"), "Arroz", None, MERCADO).unwrap();
        adicionar(&con, &ctx("ana"), "Feijão", None, MERCADO).unwrap();
        marcar(&con, &a, true).unwrap();
        limpar(&con, MERCADO).unwrap();
        assert_eq!(nomes(&con), [("Feijão".to_string(), false)]);
    }

    #[test]
    fn editar_muda_o_nome() {
        let con = banco();
        let a = adicionar(&con, &ctx("ana"), "Leite", None, MERCADO).unwrap();
        editar(&con, &a, " Leite integral ", Some(Some(9.5))).unwrap();
        assert_eq!(nomes(&con), [("Leite integral".to_string(), false)]);
        assert_eq!(listar(&con, MERCADO).unwrap()[0].valor, Some(9.5));
        // Sem dizer o valor, fica; com nenhum, sai.
        editar(&con, &a, "Leite", None).unwrap();
        assert_eq!(listar(&con, MERCADO).unwrap()[0].valor, Some(9.5));
        editar(&con, &a, "Leite integral", Some(None)).unwrap();
        assert_eq!(listar(&con, MERCADO).unwrap()[0].valor, None);
        assert_eq!(editar(&con, &a, " ", None).unwrap_err().codigo(), "argumento");
        assert_eq!(editar(&con, &a, "Leite", Some(Some(-1.0))).unwrap_err().codigo(), "argumento");
        assert_eq!(editar(&con, "nada", "x", None).unwrap_err().codigo(), "nao_existe");
    }

    #[test]
    fn repetido_com_valor_atualiza_o_valor() {
        let con = banco();
        let a = adicionar(&con, &ctx("ana"), "Pneu", None, MERCADO).unwrap();
        assert_eq!(adicionar(&con, &ctx("ana"), "pneu", Some(400.0), MERCADO).unwrap(), a);
        assert_eq!(adicionar(&con, &ctx("ana"), "Pneu", None, MERCADO).unwrap(), a);
        assert_eq!(listar(&con, MERCADO).unwrap()[0].valor, Some(400.0));
    }

    #[test]
    fn total_de_tudo_e_do_que_falta() {
        let con = banco();
        assert_eq!(total_json(&listar(&con, MERCADO).unwrap()), Value::Null);
        let a = adicionar(&con, &ctx("ana"), "Pneu", Some(400.0), MERCADO).unwrap();
        adicionar(&con, &ctx("ana"), "Óleo", Some(50.5), MERCADO).unwrap();
        adicionar(&con, &ctx("ana"), "Leite", Some(0.0), MERCADO).unwrap();
        marcar(&con, &a, true).unwrap();
        assert_eq!(total_json(&listar(&con, MERCADO).unwrap()), json!({"todos": 450.5, "falta": 50.5}));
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
            adicionar(&con, &ctx("ana"), n, None, MERCADO).unwrap();
        }
        let (itens, fora) = do_inicio(&con, 5).unwrap();
        assert_eq!(itens.iter().map(|i| i.nome.as_str()).collect::<Vec<_>>(), ["a", "b", "c", "d", "e"]);
        assert_eq!(fora, 2);
    }

    #[test]
    fn inicio_mostra_a_marcada_riscada_no_mesmo_lugar() {
        let con = banco();
        for n in ["a", "b", "c"] {
            adicionar(&con, &ctx("ana"), n, None, MERCADO).unwrap();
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
        assert!(adicionar(&con, &ctx("ana"), "Leite", None, MERCADO).is_err());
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
        let farmacia = nova_lista(&con, &ctx("ana"), "Farmácia", false).unwrap();
        adicionar(&con, &ctx("ana"), "Leite", None, MERCADO).unwrap();
        let a = adicionar(&con, &ctx("ana"), "Sabão", None, MERCADO).unwrap();
        let b = adicionar(&con, &ctx("ana"), "Sabão", None, &farmacia).unwrap();
        assert_ne!(a, b);
        adicionar(&con, &ctx("ana"), "Dipirona", None, &farmacia).unwrap();
        let da = |l: &str| listar(&con, l).unwrap().into_iter().map(|i| i.nome).collect::<Vec<_>>();
        assert_eq!(da(MERCADO), ["Leite", "Sabão"]);
        assert_eq!(da(&farmacia), ["Sabão", "Dipirona"]);
        // O Início é só o Mercado.
        assert_eq!(do_inicio(&con, 5).unwrap().0.len(), 2);
        let l = listas_json(&con, &ctx("ana"), &Perfis::new()).unwrap();
        assert_eq!(l, json!([{"id": MERCADO, "nome": "Mercado", "abertos": 2, "grupo": 0}, {"id": farmacia, "nome": "Farmácia", "abertos": 2, "grupo": 1}]));
    }

    #[test]
    fn limpar_e_so_da_lista_aberta() {
        let con = banco();
        let casa = nova_lista(&con, &ctx("ana"), "Casa", false).unwrap();
        let a = adicionar(&con, &ctx("ana"), "Arroz", None, MERCADO).unwrap();
        let b = adicionar(&con, &ctx("ana"), "Lâmpada", None, &casa).unwrap();
        marcar(&con, &a, true).unwrap();
        marcar(&con, &b, true).unwrap();
        limpar(&con, &casa).unwrap();
        assert_eq!(nomes(&con), [("Arroz".to_string(), true)]);
        assert!(listar(&con, &casa).unwrap().is_empty());
    }

    #[test]
    fn mover_para_outra_lista() {
        let con = banco();
        let farmacia = nova_lista(&con, &ctx("ana"), "Farmácia", false).unwrap();
        let a = adicionar(&con, &ctx("ana"), "Dipirona", None, MERCADO).unwrap();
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
        assert_eq!(nova_lista(&con, &ctx("ana"), " ", false).unwrap_err().codigo(), "argumento");
        let a = nova_lista(&con, &ctx("ana"), "Presentes", false).unwrap();
        assert_eq!(nova_lista(&con, &ctx("ana"), " presentes ", false).unwrap(), a);
        assert_eq!(renomear_lista(&con, &ctx("ana"), &a, "Mercado", None).unwrap_err().codigo(), "ja_existe");
        renomear_lista(&con, &ctx("ana"), &a, "Natal", None).unwrap();
        renomear_lista(&con, &ctx("ana"), MERCADO, "Feira", None).unwrap();
        adicionar(&con, &ctx("ana"), "Livro", None, &a).unwrap();
        adicionar(&con, &ctx("ana"), "Pão", None, MERCADO).unwrap();
        assert_eq!(apagar_lista(&con, MERCADO).unwrap_err().codigo(), "negado");
        apagar_lista(&con, &a).unwrap();
        assert_eq!(listas_json(&con, &ctx("ana"), &Perfis::new()).unwrap(), json!([{"id": MERCADO, "nome": "Feira", "abertos": 1, "grupo": 0}]));
        assert_eq!(adicionar(&con, &ctx("ana"), "Livro", None, &a).unwrap_err().codigo(), "nao_existe");
        let todos: Vec<Item> = ler(&con, CHAVE).unwrap();
        assert_eq!(todos.len(), 1);
    }

    #[test]
    fn abas_de_todos_minhas_e_dos_outros_cada_uma_na_sua_ordem() {
        let con = banco();
        let casa = nova_lista(&con, &ctx("ana"), "Casa", false).unwrap();
        let bia = nova_lista(&con, &ctx("bia"), "Bia", true).unwrap();
        let ana = nova_lista(&con, &ctx("ana"), "Ana", true).unwrap();
        let carro = nova_lista(&con, &ctx("ana"), "Carro", true).unwrap();
        let abas = |quem: &str| -> Vec<String> {
            let v = listas_json(&con, &ctx(quem), &Perfis::new()).unwrap();
            v.as_array().unwrap().iter().map(|l| l["nome"].as_str().unwrap().to_string()).collect()
        };
        assert_eq!(abas("ana"), ["Mercado", "Casa", "Ana", "Carro", "Bia"]);
        assert_eq!(abas("bia"), ["Mercado", "Casa", "Bia", "Ana", "Carro"]);
        ordenar_listas(&con, &ctx("ana"), &[carro.clone(), ana.clone()]).unwrap();
        assert_eq!(abas("ana"), ["Mercado", "Casa", "Carro", "Ana", "Bia"]);
        assert_eq!(abas("bia"), ["Mercado", "Casa", "Bia", "Carro", "Ana"]);
        // O Mercado e as dos outros não se mexem.
        assert_eq!(ordenar_listas(&con, &ctx("ana"), &[bia]).unwrap_err().codigo(), "negado");
        assert_eq!(ordenar_listas(&con, &ctx("ana"), &[casa, MERCADO.into()]).unwrap_err().codigo(), "negado");
    }

    #[test]
    fn lista_so_minha_todos_veem_com_o_perfil_da_dona() {
        let con = banco();
        let carro = nova_lista(&con, &ctx("ana"), "Carro", true).unwrap();
        perfil::definir(&con, &ctx("ana"), Some("🦊"), None, None).unwrap();
        let p = perfil::perfis(&con).unwrap();
        let da_bia = listas_json(&con, &ctx("bia"), &p).unwrap();
        assert_eq!(da_bia[1]["dona"]["emoji"], "🦊");
        assert_eq!(da_bia[1]["travada"], true);
        let da_ana = listas_json(&con, &ctx("ana"), &p).unwrap();
        assert_eq!(da_ana[1]["travada"], false);
        assert!(da_ana[0].get("dona").is_none());
        // Só a dona muda de quem ela é; o Mercado é de todos.
        assert_eq!(renomear_lista(&con, &ctx("bia"), &carro, "Carro", Some(false)).unwrap_err().codigo(), "negado");
        assert_eq!(renomear_lista(&con, &ctx("ana"), MERCADO, "Mercado", Some(true)).unwrap_err().codigo(), "negado");
        renomear_lista(&con, &ctx("ana"), &carro, "Carro", Some(false)).unwrap();
        assert!(listas_json(&con, &ctx("bia"), &p).unwrap()[1].get("dona").is_none());
        // Renomear sem dizer de quem mantém.
        renomear_lista(&con, &ctx("ana"), &carro, "Carro", Some(true)).unwrap();
        renomear_lista(&con, &ctx("ana"), &carro, "Moto", None).unwrap();
        assert_eq!(listas_json(&con, &ctx("bia"), &p).unwrap()[1]["dona"]["usuario"], "ana");
    }
}
