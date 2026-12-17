//! O nome que a família dá a uma assinatura da Dinzo (`dinzo.assinatura`): fica no espaço
//! (`dinzo:assinaturas:nomes`, `{id: nome}`) e vale sobre a cópia do painel, também depois da próxima busca.

use rusqlite::Connection;
use serde_json::{Value, json};

use super::copias::{NOMES, PAINEL, com_nomes, guardar, ler};
use crate::bancos::Erro;

/// `dinzo.assinatura` (`id`, `nome`; vazio volta ao da Dinzo): grava e já reescreve o painel guardado.
pub fn renomear(con: &Connection, a: &Value) -> Result<Value, Erro> {
    let id = a["id"].as_str().filter(|i| !i.is_empty()).ok_or_else(|| Erro::Argumento("id".into()))?;
    let nome = a["nome"].as_str().unwrap_or("").trim();
    let Some(mut painel) = ler(con, PAINEL)? else {
        return Err(Erro::NaoExiste(format!("assinatura {id}")));
    };
    let tem = painel["subscriptions"].as_array().is_some_and(|l| l.iter().any(|s| s["id"] == id));
    if !tem {
        return Err(Erro::NaoExiste(format!("assinatura {id}")));
    }
    let mut nomes = ler(con, NOMES)?.unwrap_or_else(|| json!({}));
    let Some(o) = nomes.as_object_mut() else {
        return Err(Erro::Argumento(format!("{NOMES} ilegível")));
    };
    if nome.is_empty() {
        o.remove(id);
    } else {
        o.insert(id.into(), nome.into());
    }
    guardar(con, NOMES, &nomes)?;
    com_nomes(con, &mut painel)?;
    guardar(con, PAINEL, &painel)?;
    Ok(Value::Null)
}

#[cfg(test)]
mod testes {
    use super::*;

    fn painel_da_dinzo() -> serde_json::Value {
        json!({"subscriptions": [{"id": "s1", "merchant_name": "Anthropic"}, {"id": "s2", "merchant_name": "Netflix"}]})
    }

    #[test]
    fn assinatura_renomeada_fica_com_o_nome_dado() {
        let (_d, con) = crate::metodos::teste::banco();
        guardar(&con, PAINEL, &painel_da_dinzo()).unwrap();
        renomear(&con, &json!({"id": "s1", "nome": " Claude "})).unwrap();
        let p = ler(&con, PAINEL).unwrap().unwrap();
        assert_eq!(p["subscriptions"][0]["merchant_name"], "Claude");
        assert_eq!(p["subscriptions"][0]["merchant_name_dinzo"], "Anthropic");
        assert_eq!(p["subscriptions"][1]["merchant_name"], "Netflix");
        assert_eq!(ler(&con, NOMES).unwrap().unwrap(), json!({"s1": "Claude"}));
        // A próxima busca da Dinzo traz o nome dela; o dado fica.
        let mut novo = painel_da_dinzo();
        com_nomes(&con, &mut novo).unwrap();
        assert_eq!(novo["subscriptions"][0]["merchant_name"], "Claude");
        // Sem nome, volta o da Dinzo.
        renomear(&con, &json!({"id": "s1", "nome": ""})).unwrap();
        let p = ler(&con, PAINEL).unwrap().unwrap();
        assert_eq!(p["subscriptions"][0]["merchant_name"], "Anthropic");
        assert!(p["subscriptions"][0].get("merchant_name_dinzo").is_none());
        assert_eq!(ler(&con, NOMES).unwrap().unwrap(), json!({}));
    }

    #[test]
    fn assinatura_que_o_espaco_nao_tem_e_erro() {
        let (_d, con) = crate::metodos::teste::banco();
        guardar(&con, PAINEL, &painel_da_dinzo()).unwrap();
        assert_eq!(renomear(&con, &json!({"id": "outra", "nome": "X"})).unwrap_err().codigo(), "nao_existe");
        assert!(renomear(&con, &json!({"nome": "X"})).is_err());
    }
}
