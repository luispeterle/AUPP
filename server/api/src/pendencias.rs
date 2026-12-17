//! O que a sincronização da Dinzo deixa para a pessoa decidir (`DinzoAutoSync.reviewReasons` e a tela de revisão):
//! conflitos com uma edição feita aqui, lançamentos que sumiram da Dinzo e novos sem categoria. A lista fica na
//! `space_prefs` do espaço (`dinzo:pendencias`, o app mostra em qualquer tela) e as escolhas em `dinzo:decisoes`;
//! a próxima sincronização aplica o que foi escolhido.

use std::collections::HashMap;

use rusqlite::Connection;
use serde_json::{Value, json};

use crate::bancos::Erro;
use crate::dinzo::motor::{Item, Plano, Retrato, Tipo};

pub const PENDENCIAS: &str = "dinzo:pendencias";
pub const DECISOES: &str = "dinzo:decisoes";

/// `reviewReasons`: o que para a sincronização automática, em palavras.
pub fn motivos(plano: &Plano) -> Vec<String> {
    let conflitos = plano.do_tipo(Tipo::Conflito).count();
    let removidos = plano.do_tipo(Tipo::Apagar).filter(|i| i.motivo.is_none() || !i.selecionado).count();
    let sem_categoria = plano.itens.iter().filter(|i| i.selecionado && i.precisa_categoria()).count();
    let mut v = Vec::new();
    if conflitos > 0 {
        v.push(format!("{conflitos} {}", if conflitos == 1 { "conflito" } else { "conflitos" }));
    }
    if removidos > 0 {
        v.push(format!("{removidos} {} na Dinzo", if removidos == 1 { "removido" } else { "removidos" }));
    }
    if sem_categoria > 0 {
        v.push(format!("{sem_categoria} sem categoria"));
    }
    v
}

/// Como uma pendência se chama: a transação da Dinzo, ou o lançamento quando a transação sumiu.
pub fn chave(i: &Item) -> String {
    match (&i.transacao, &i.existente) {
        (Some(t), _) => format!("tx:{}", t.id),
        (None, Some(r)) => format!("reg:{}", r.id),
        _ => String::new(),
    }
}

fn retrato(r: Option<&Retrato>) -> Value {
    r.map(|r| json!({"titulo": r.titulo, "valor": r.valor, "data": r.data, "categoria": r.categoria, "carteira": r.carteira}))
        .unwrap_or(Value::Null)
}

/// O que a tela mostra de uma pendência.
pub fn descrever(i: &Item) -> Value {
    let tipo = match i.tipo {
        Tipo::Conflito => "conflito",
        Tipo::Apagar => "sumiu",
        _ => "sem_categoria",
    };
    let local = i.existente.as_ref().map(|r| Retrato::do_registro(r, None, &[]));
    json!({"chave": chave(i), "tipo": tipo, "dinzo": retrato(i.desejado.as_ref().or(i.origem.as_ref())), "aqui": retrato(local.as_ref()),
        "registro": i.existente.as_ref().map(|r| r.id)})
}

/// Guarda a lista do que espera a pessoa (vazia apaga).
pub fn guardar(con: &Connection, itens: &[Item]) -> Result<(), Erro> {
    let lista: Vec<Value> = itens.iter().map(descrever).collect();
    con.execute("INSERT OR REPLACE INTO space_prefs (key, value) VALUES (?1, ?2)", (PENDENCIAS, (!lista.is_empty()).then(|| Value::Array(lista).to_string())))?;
    Ok(())
}

pub fn listar(con: &Connection) -> Result<Value, Erro> {
    let texto: Option<String> = con.query_row("SELECT value FROM space_prefs WHERE key = ?1", [PENDENCIAS], |r| r.get(0)).ok().flatten();
    Ok(texto.and_then(|t| serde_json::from_str(&t).ok()).unwrap_or(json!([])))
}

pub fn decisoes(con: &Connection) -> Result<HashMap<String, String>, Erro> {
    let texto: Option<String> = con.query_row("SELECT value FROM space_prefs WHERE key = ?1", [DECISOES], |r| r.get(0)).ok().flatten();
    Ok(texto.and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default())
}

fn gravar_decisoes(con: &Connection, d: &HashMap<String, String>) -> Result<(), Erro> {
    con.execute("INSERT OR REPLACE INTO space_prefs (key, value) VALUES (?1, ?2)", (DECISOES, (!d.is_empty()).then(|| json!(d).to_string())))?;
    Ok(())
}

/// Guarda a escolha da pessoa para [chave]: `aceitar` (o que a Dinzo diz), `manter` (o daqui), `apagar`, ou
/// `categoria:<nome>`. Só vale para o que ainda está pendente; resolvida antes, `ja_resolvida`.
pub fn decidir(con: &Connection, chave: &str, escolha: &str) -> Result<(), Erro> {
    let pendente = listar(con)?.as_array().is_some_and(|l| l.iter().any(|p| p["chave"] == chave));
    let mut d = decisoes(con)?;
    if !pendente || d.contains_key(chave) {
        return Err(Erro::Argumento("ja_resolvida".into()));
    }
    d.insert(chave.into(), escolha.into());
    gravar_decisoes(con, &d)?;
    // Sai da lista na hora: a próxima sincronização aplica.
    let lista: Vec<Value> = listar(con)?.as_array().cloned().unwrap_or_default().into_iter().filter(|p| p["chave"] != chave).collect();
    con.execute("INSERT OR REPLACE INTO space_prefs (key, value) VALUES (?1, ?2)", (PENDENCIAS, (!lista.is_empty()).then(|| Value::Array(lista).to_string())))?;
    Ok(())
}

/// Separa o plano: o que a pessoa já decidiu (com a escolha aplicada, entra mesmo sendo revisão), e o resto.
pub fn com_decisoes(itens: Vec<Item>, d: &HashMap<String, String>) -> (Vec<Item>, Vec<Item>, Vec<String>) {
    let (mut decididos, mut resto, mut usadas) = (Vec::new(), Vec::new(), Vec::new());
    for mut i in itens {
        let Some(escolha) = d.get(&chave(&i)) else {
            resto.push(i);
            continue;
        };
        usadas.push(chave(&i));
        match escolha.as_str() {
            "aceitar" if i.tipo == Tipo::Conflito => {
                i.tipo = Tipo::Atualizar;
                i.selecionado = true;
            }
            "manter" => i.selecionado = false,
            "apagar" => i.selecionado = true,
            c => {
                if let (Some(nome), Some(desejado)) = (c.strip_prefix("categoria:"), i.desejado.as_mut()) {
                    desejado.categoria = Some(nome.to_string());
                    i.selecionado = true;
                }
            }
        }
        decididos.push(i);
    }
    (decididos, resto, usadas)
}

/// Tira as decisões já aplicadas.
pub fn esquecer(con: &Connection, usadas: &[String]) -> Result<(), Erro> {
    let mut d = decisoes(con)?;
    for u in usadas {
        d.remove(u);
    }
    gravar_decisoes(con, &d)
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::dinzo::modelos::Transacao;
    use crate::dinzo::motor::{Motivo, Registro};

    fn registro(id: &str) -> Registro {
        Registro {
            id: 1,
            titulo: Some("Resgate para o C6".into()),
            valor: Some(489.29),
            data: "20261119".into(),
            dinzo_id: Some(id.into()),
            ..Default::default()
        }
    }

    fn tx() -> Transacao {
        Transacao {
            id: "tx".into(),
            data: "2026-11-19".into(),
            tipo: "CREDIT".into(),
            valor: 489.29,
            descricao: "CDB C6 LIM. GARANT.".into(),
            conta: "c6".into(),
            ..Default::default()
        }
    }

    fn item(tipo: Tipo) -> Item {
        Item {
            tipo,
            transacao: None,
            origem: None,
            desejado: None,
            descricao: None,
            tipo_categoria: None,
            existente: None,
            motivo: None,
            selecionado: matches!(tipo, Tipo::Criar | Tipo::Atualizar | Tipo::Apagar),
        }
    }

    #[test]
    fn a_record_the_app_now_skips_by_its_own_rule_goes_without_asking() {
        let i = Item {
            transacao: Some(tx()),
            existente: Some(registro("tx")),
            motivo: Some(Motivo::Investimento),
            ..item(Tipo::Apagar)
        };
        assert!(motivos(&Plano { itens: vec![i] }).is_empty());
    }

    #[test]
    fn a_transaction_gone_from_the_dinzo_is_asked() {
        let i = Item {
            existente: Some(registro("tx")),
            ..item(Tipo::Apagar)
        };
        assert_eq!(motivos(&Plano { itens: vec![i] }), ["1 removido na Dinzo"]);
    }

    #[test]
    fn a_record_edited_here_is_asked_whatever_the_reason() {
        let i = Item {
            transacao: Some(tx()),
            existente: Some(registro("tx")),
            motivo: Some(Motivo::Investimento),
            selecionado: false,
            ..item(Tipo::Apagar)
        };
        assert!(!motivos(&Plano { itens: vec![i] }).is_empty());
    }

    fn retrato(categoria: Option<&str>) -> Retrato {
        Retrato {
            titulo: "Loja".into(),
            valor: -19.4,
            data: "2026-12-15".into(),
            categoria: categoria.map(str::to_string),
            carteira: Some(1),
            ..Default::default()
        }
    }

    fn pix() -> Transacao {
        Transacao {
            id: "pix".into(),
            data: "2026-12-15".into(),
            tipo: "DEBIT".into(),
            valor: 19.4,
            descricao: "Pix LOJA".into(),
            conta: "pj".into(),
            ..Default::default()
        }
    }

    fn criar(categoria: Option<&str>) -> Item {
        Item {
            transacao: Some(pix()),
            origem: Some(retrato(categoria)),
            desejado: Some(retrato(categoria)),
            ..item(Tipo::Criar)
        }
    }

    fn sumida() -> Item {
        Item {
            existente: Some(Registro {
                id: 2,
                dinzo_id: Some("sumida".into()),
                data: "20261209".into(),
                valor: Some(-50.0),
                ..Default::default()
            }),
            ..item(Tipo::Apagar)
        }
    }

    #[test]
    fn what_needs_no_review_is_applied() {
        let pronto = criar(Some("Serviços"));
        assert_eq!(Plano { itens: vec![pronto.clone(), sumida()] }.sem_revisao().itens, [pronto]);
    }

    #[test]
    fn a_conflict_is_left_for_the_user_untouched() {
        let c = Item {
            transacao: Some(pix()),
            existente: sumida().existente,
            desejado: Some(retrato(Some("Serviços"))),
            selecionado: false,
            ..item(Tipo::Conflito)
        };
        assert!(Plano { itens: vec![c] }.sem_revisao().itens.is_empty());
    }

    #[test]
    fn a_new_one_without_category_waits() {
        assert!(Plano { itens: vec![criar(None)] }.sem_revisao().itens.is_empty());
    }

    #[test]
    fn a_record_the_app_skips_by_its_own_rule_still_goes() {
        let pulada = Item {
            transacao: Some(pix()),
            existente: sumida().existente,
            motivo: Some(Motivo::Investimento),
            ..item(Tipo::Apagar)
        };
        assert_eq!(Plano { itens: vec![pulada.clone()] }.sem_revisao().itens, [pulada]);
    }

    #[test]
    fn decidir_resolver_duas_vezes_da_ja_resolvida_e_a_escolha_entra_no_plano() {
        let (_d, con) = crate::metodos::teste::banco();
        let semcat = criar(None);
        guardar(&con, &[semcat.clone(), sumida()]).unwrap();
        assert_eq!(listar(&con).unwrap().as_array().unwrap().len(), 2);
        decidir(&con, "tx:pix", "categoria:Mercado").unwrap();
        assert_eq!(decidir(&con, "tx:pix", "categoria:Outra").unwrap_err().to_string(), "ja_resolvida");
        assert_eq!(listar(&con).unwrap().as_array().unwrap().len(), 1);
        let (decididos, resto, usadas) = com_decisoes(vec![semcat, sumida()], &decisoes(&con).unwrap());
        assert_eq!(decididos[0].desejado.as_ref().unwrap().categoria.as_deref(), Some("Mercado"));
        assert!(!decididos[0].precisa_revisao());
        assert_eq!(resto.len(), 1);
        esquecer(&con, &usadas).unwrap();
        assert!(decisoes(&con).unwrap().is_empty());
    }
}
