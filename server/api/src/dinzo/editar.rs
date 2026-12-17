//! O app muda o nome ou a categoria de uma transação na Dinzo pelo servidor, com a chave dele: quem não tem a ponte
//! (a Laís) edita igual. Só transações ligadas a um lançamento do espaço do pedido. E a lista das categorias de lá.

use std::sync::Arc;

use rusqlite::{Connection, OptionalExtension};
use serde_json::Value;

use super::modelos::Categoria;
use super::motor::SEM_CATEGORIA;
use crate::Estado;
use crate::bancos::Erro;

/// `dinzo.renomear` (`id`, `titulo`), `dinzo.categoria` (`id`, `nome`, `pai`; sem nome ou "Sem categoria", tira) e
/// `dinzo.categorias`; `None` para os outros.
pub async fn pedido(estado: &Arc<Estado>, espaco: &str, m: &str, a: &Value) -> Option<Result<Value, Erro>> {
    match m {
        "dinzo.renomear" | "dinzo.categoria" => Some(editar(estado, espaco, m, a).await),
        "dinzo.categorias" => Some(categorias(estado).await),
        "dinzo.assinatura" => Some(estado.bancos.com(espaco, |con| super::assinaturas::renomear(con, a))),
        _ => None,
    }
}

fn sem_chave() -> Erro {
    Erro::Argumento("O servidor está sem a chave da Dinzo".into())
}

async fn categorias(estado: &Arc<Estado>) -> Result<Value, Erro> {
    let dinzo = crate::trabalhos::dinzo(estado).ok_or_else(sem_chave)?;
    dinzo.categorias_brutas().await.map(Value::from).map_err(|e| Erro::Argumento(e.to_string()))
}

async fn editar(estado: &Arc<Estado>, espaco: &str, m: &str, a: &Value) -> Result<Value, Erro> {
    let id = a["id"].as_str().filter(|i| !i.is_empty()).ok_or_else(|| Erro::Argumento("id".into()))?.to_string();
    if !estado.bancos.com(espaco, |con| do_espaco(con, &id))? {
        return Err(Erro::Negado);
    }
    let dinzo = crate::trabalhos::dinzo(estado).ok_or_else(sem_chave)?;
    let r = if m == "dinzo.renomear" {
        let titulo = a["titulo"].as_str().filter(|t| !t.trim().is_empty()).ok_or_else(|| Erro::Argumento("titulo".into()))?;
        dinzo.renomear(&id, titulo).await
    } else {
        let categoria = match a["nome"].as_str().filter(|n| *n != SEM_CATEGORIA) {
            None => None,
            Some(nome) => {
                let todas = dinzo.categorias().await.map_err(|e| Erro::Argumento(e.to_string()))?;
                Some(categoria_de(&todas, nome, a["pai"].as_str())?)
            }
        };
        dinzo.mudar_categoria(&id, categoria.as_deref()).await
    };
    r.map(|_| Value::Null).map_err(|e| Erro::Argumento(e.to_string()))
}

/// Se a transação [id] é de um lançamento deste espaço.
fn do_espaco(con: &mut Connection, id: &str) -> Result<bool, Erro> {
    Ok(con.query_row("SELECT 1 FROM records WHERE dinzo_id = ?1", [id], |_| Ok(())).optional()?.is_some())
}

/// A categoria da Dinzo chamada [nome]; com várias de mesmo nome, a de pai [pai].
fn categoria_de(todas: &[Categoria], nome: &str, pai: Option<&str>) -> Result<String, Erro> {
    let titulo_de = |id: &Option<String>| id.as_ref().and_then(|i| todas.iter().find(|c| &c.id == i)).map(|c| c.titulo.as_str());
    let iguais: Vec<&Categoria> = todas.iter().filter(|c| c.titulo == nome).collect();
    let escolhida = iguais.iter().find(|c| titulo_de(&c.pai) == pai).or(iguais.first());
    escolhida.map(|c| c.id.clone()).ok_or_else(|| Erro::Argumento(format!("a categoria \"{nome}\" não existe na Dinzo")))
}

#[cfg(test)]
mod testes {
    use super::*;

    fn cat(id: &str, titulo: &str, pai: Option<&str>) -> Categoria {
        Categoria {
            id: id.into(),
            titulo: titulo.into(),
            pai: pai.map(str::to_string),
            cor: None,
        }
    }

    #[test]
    fn categoria_de_mesmo_nome_escolhe_pelo_pai() {
        let todas = [
            cat("c", "Casa", None),
            cat("l", "Lazer", None),
            cat("o1", "Outros", Some("c")),
            cat("o2", "Outros", Some("l")),
        ];
        assert_eq!(categoria_de(&todas, "Outros", Some("Lazer")).unwrap(), "o2");
        assert_eq!(categoria_de(&todas, "Outros", None).unwrap(), "o1");
        assert_eq!(categoria_de(&todas, "Lazer", None).unwrap(), "l");
        assert!(categoria_de(&todas, "Viagem", None).is_err());
    }

    #[test]
    fn so_transacao_de_lancamento_do_espaco() {
        let dir = tempfile::tempdir().unwrap();
        let caminho = crate::bancos::teste::banco_vazio(dir.path(), "eu");
        let mut con = Connection::open(caminho).unwrap();
        con.execute("INSERT INTO records (value, datetime, dinzo_id) VALUES (-10, 0, 'tx-1')", []).unwrap();
        assert!(do_espaco(&mut con, "tx-1").unwrap());
        assert!(!do_espaco(&mut con, "tx-2").unwrap());
    }
}
