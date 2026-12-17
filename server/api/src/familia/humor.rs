//! O humor do dia (`familia:humor`): um dos humores e uma frase opcional por pessoa; só o de hoje fica.

use chrono::NaiveDate;
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::{Contexto, gravar, ler};
use crate::bancos::Erro;

pub(crate) const CHAVE: &str = "familia:humor";

const NOTA_MAX: usize = 140;

/// Os humores, na ordem do Início. O número (`carinha`) é o que fica gravado: um novo ganha o próximo, em qualquer
/// lugar da lista.
const HUMORES: [(u8, &str, &str); 7] = [
    (1, "😡", "Estressado"),
    (2, "🙁", "Chateado"),
    (3, "😫", "Cansado"),
    (7, "😌", "Tranquilo"),
    (4, "🥰", "Dengosinho"),
    (5, "😏", "Transante"),
    (6, "🤩", "Muito feliz"),
];

fn humor_de(carinha: u8) -> Option<(&'static str, &'static str)> {
    HUMORES.iter().find(|h| h.0 == carinha).map(|&(_, emoji, nome)| (emoji, nome))
}

/// Os humores para escolher.
pub fn opcoes_json() -> Value {
    HUMORES.iter().map(|(carinha, emoji, nome)| json!({"carinha": carinha, "emoji": emoji, "nome": nome})).collect()
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Humor {
    pub usuario: String,
    /// O dia em São Paulo (`YYYY-MM-DD`).
    pub dia: String,
    /// Qual dos [HUMORES], pelo número.
    pub carinha: u8,
    pub nota: Option<String>,
}

/// O de hoje de quem pede, no lugar do que havia; os de outros dias saem.
pub fn definir(con: &Connection, ctx: &Contexto, carinha: u8, nota: Option<&str>) -> Result<(), Erro> {
    if humor_de(carinha).is_none() {
        return Err(Erro::Argumento("carinha".into()));
    }
    let nota = nota.map(str::trim).filter(|n| !n.is_empty()).map(|n| n.chars().take(NOTA_MAX).collect::<String>());
    let hoje = ctx.hoje.format("%Y-%m-%d").to_string();
    let mut todos: Vec<Humor> = ler(con, CHAVE)?;
    todos.retain(|h| h.dia == hoje && h.usuario != ctx.usuario);
    todos.push(Humor {
        usuario: ctx.usuario.clone(),
        dia: hoje,
        carinha,
        nota,
    });
    gravar(con, CHAVE, &todos)
}

/// Os de hoje das pessoas da família.
pub fn de_hoje<'a>(todos: &'a [Humor], familia: &[String], hoje: NaiveDate) -> Vec<&'a Humor> {
    let hoje = hoje.format("%Y-%m-%d").to_string();
    todos.iter().filter(|h| h.dia == hoje && familia.contains(&h.usuario)).collect()
}

/// Para o Início: o de hoje de cada pessoa, eu primeiro.
pub fn hoje_json(con: &Connection, ctx: &Contexto) -> Result<Vec<Value>, Erro> {
    let todos: Vec<Humor> = ler(con, CHAVE)?;
    let mut vistos = de_hoje(&todos, &ctx.usuarios(), ctx.hoje);
    vistos.sort_by_key(|h| h.usuario != ctx.usuario);
    Ok(vistos
        .into_iter()
        .map(|h| {
            let (emoji, como) = humor_de(h.carinha).unwrap_or(("", ""));
            json!({"usuario": h.usuario, "nome": ctx.nome_de(&h.usuario), "carinha": h.carinha, "emoji": emoji, "como": como,
                   "nota": h.nota, "meu": h.usuario == ctx.usuario})
        })
        .collect())
}

/// `humor.*`: a resposta e se gravou.
pub fn chamar(con: &Connection, ctx: &Contexto, m: &str, a: &Value) -> Result<(Value, bool), Erro> {
    match m {
        "humor.definir" => {
            let carinha = a["carinha"].as_u64().unwrap_or(0).min(255) as u8;
            definir(con, ctx, carinha, a["nota"].as_str()).map(|_| (Value::Null, true))
        }
        "humor.hoje" => Ok((json!({"humor": hoje_json(con, ctx)?, "humores": opcoes_json()}), false)),
        _ => Err(Erro::NaoExiste(m.to_string())),
    }
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::familia::teste::{banco, ctx};

    fn h(usuario: &str, dia: &str, carinha: u8) -> Humor {
        Humor {
            usuario: usuario.into(),
            dia: dia.into(),
            carinha,
            nota: None,
        }
    }

    #[test]
    fn definir_de_novo_troca() {
        let con = banco();
        definir(&con, &ctx("ana"), 2, None).unwrap();
        definir(&con, &ctx("ana"), 4, Some("melhorou")).unwrap();
        let todos: Vec<Humor> = ler(&con, CHAVE).unwrap();
        assert_eq!(todos.len(), 1);
        assert_eq!((todos[0].carinha, todos[0].nota.as_deref()), (4, Some("melhorou")));
    }

    #[test]
    fn ontem_nao_aparece() {
        let hoje = ctx("ana").hoje;
        let todos = [h("ana", "2027-03-09", 3), h("bia", "2027-03-10", 5), h("caio", "2027-03-10", 1)];
        let vistos = de_hoje(&todos, &["ana".into(), "bia".into()], hoje);
        assert_eq!(vistos.iter().map(|h| h.usuario.as_str()).collect::<Vec<_>>(), ["bia"]);
    }

    #[test]
    fn carinha_que_nao_existe_e_erro() {
        let con = banco();
        assert_eq!(definir(&con, &ctx("ana"), 0, None).unwrap_err().to_string(), "carinha");
        assert_eq!(definir(&con, &ctx("ana"), 8, None).unwrap_err().to_string(), "carinha");
        definir(&con, &ctx("ana"), 7, None).unwrap();
    }

    #[test]
    fn os_humores_com_emoji_e_nome_e_o_novo_no_meio_sem_mudar_os_numeros() {
        assert_eq!(
            opcoes_json(),
            json!([
                {"carinha": 1, "emoji": "😡", "nome": "Estressado"},
                {"carinha": 2, "emoji": "🙁", "nome": "Chateado"},
                {"carinha": 3, "emoji": "😫", "nome": "Cansado"},
                {"carinha": 7, "emoji": "😌", "nome": "Tranquilo"},
                {"carinha": 4, "emoji": "🥰", "nome": "Dengosinho"},
                {"carinha": 5, "emoji": "😏", "nome": "Transante"},
                {"carinha": 6, "emoji": "🤩", "nome": "Muito feliz"},
            ])
        );
        let con = banco();
        definir(&con, &ctx("ana"), 4, None).unwrap();
        let v = hoje_json(&con, &ctx("ana")).unwrap();
        assert_eq!((v[0]["emoji"].as_str(), v[0]["como"].as_str()), (Some("🥰"), Some("Dengosinho")));
    }

    #[test]
    fn nota_cortada_em_140_e_vazia_some() {
        let con = banco();
        definir(&con, &ctx("ana"), 3, Some(&"á".repeat(200))).unwrap();
        let todos: Vec<Humor> = ler(&con, CHAVE).unwrap();
        assert_eq!(todos[0].nota.as_ref().unwrap().chars().count(), 140);
        definir(&con, &ctx("ana"), 3, Some("   ")).unwrap();
        let todos: Vec<Humor> = ler(&con, CHAVE).unwrap();
        assert_eq!(todos[0].nota, None);
    }
}
