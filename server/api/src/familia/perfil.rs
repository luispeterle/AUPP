//! O perfil de cada um da família (`familia:perfis`): um emoji e uma cor, para saber de quem é cada coisa sem
//! depender da inicial (duas pessoas podem começar com a mesma letra). Sem emoji, a inicial; sem cor escolhida,
//! uma pela ordem dos usuários.

use std::collections::BTreeMap;

use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::{Contexto, gravar, ler};
use crate::bancos::Erro;

pub const CHAVE: &str = "familia:perfis";

/// As cores: o nome que fica gravado e a cor que o app desenha.
pub const CORES: [(&str, &str); 8] = [
    ("verde", "#3FA66B"),
    ("azul", "#4F7DF3"),
    ("rosa", "#E0659A"),
    ("laranja", "#EE8A3C"),
    ("roxo", "#8B63D9"),
    ("turquesa", "#1FA5A5"),
    ("vermelho", "#D9534F"),
    ("grafite", "#5F6B78"),
];

/// Os emojis sugeridos no perfil; qualquer outro também vale.
pub const EMOJIS: &[&str] = &[
    "🦍", "🐺", "🦅", "🦈", "🐗", "🐂", "🦁", "🐯", "🐻", "🦊", "🐼", "🐨", "🐱", "🐶", "🐰", "🐸", "🐧", "🦄", "💪", "🧔", "🤠", "😎", "🗿", "💀", "🔥", "⚡",
    "🍺", "🥩", "🎮", "🎸", "⚽", "🏀", "🏋️", "🏍️", "🏎️", "🚗", "🔧", "🪓", "🚀", "🎧", "☕", "🍕", "🌸", "🌻", "🌙", "⭐", "🍀", "🌊",
];

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
pub struct Perfil {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub emoji: Option<String>,
    /// Um dos nomes de [CORES].
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cor: Option<String>,
    /// O nome que a pessoa se deu; sem ele, o de `usuarios.json`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub nome: Option<String>,
}

pub type Perfis = BTreeMap<String, Perfil>;

pub fn perfis(con: &Connection) -> Result<Perfis, Erro> {
    ler(con, CHAVE)
}

fn hex(cor: &str) -> Option<&'static str> {
    CORES.iter().find(|(n, _)| *n == cor).map(|(_, h)| *h)
}

/// A cor de quem não escolheu: pela ordem do usuário entre os da família, a mesma em todo aparelho.
fn cor_padrao(ctx: &Contexto, usuario: &str) -> &'static str {
    let mut todos = ctx.usuarios();
    todos.sort();
    let i = todos.iter().position(|u| u == usuario).unwrap_or(0);
    CORES[i % CORES.len()].1
}

/// Uma pessoa como o app a desenha: usuário, nome (o do perfil, senão o de `usuarios.json`), emoji (sem ele, `null`:
/// o app põe a inicial), a cor e o espaço dela (o id dela nas `pessoas` da Dinzo).
pub fn pessoa_json(perfis: &Perfis, ctx: &Contexto, usuario: &str) -> Value {
    let p = perfis.get(usuario).cloned().unwrap_or_default();
    let cor = p.cor.as_deref().and_then(hex).unwrap_or_else(|| cor_padrao(ctx, usuario));
    let nome = p.nome.clone().unwrap_or_else(|| ctx.nome_de(usuario));
    json!({"usuario": usuario, "nome": nome, "emoji": p.emoji, "cor": cor, "cor_nome": p.cor, "espaco": ctx.espaco_de(usuario)})
}

/// O que o perfil oferece para escolher.
pub fn opcoes_json() -> Value {
    json!({
        "cores": CORES.iter().map(|(nome, hex)| json!({"nome": nome, "hex": hex})).collect::<Vec<_>>(),
        "emojis": EMOJIS,
    })
}

/// O perfil de quem pede. Emoji vazio volta à inicial; cor vazia, à da ordem; nome vazio (ou sem ele), ao de
/// `usuarios.json`.
pub fn definir(con: &Connection, ctx: &Contexto, emoji: Option<&str>, cor: Option<&str>, nome: Option<&str>) -> Result<(), Erro> {
    let emoji = emoji.map(str::trim).filter(|e| !e.is_empty());
    if emoji.is_some_and(|e| e.chars().count() > 8) {
        return Err(Erro::Argumento("emoji".into()));
    }
    let cor = cor.map(str::trim).filter(|c| !c.is_empty());
    if cor.is_some_and(|c| hex(c).is_none()) {
        return Err(Erro::Argumento("cor".into()));
    }
    let nome = nome.map(str::trim).filter(|n| !n.is_empty());
    if nome.is_some_and(|n| n.chars().count() > 40) {
        return Err(Erro::Argumento("nome".into()));
    }
    let mut todos = perfis(con)?;
    todos.insert(
        ctx.usuario.clone(),
        Perfil {
            emoji: emoji.map(str::to_string),
            cor: cor.map(str::to_string),
            nome: nome.map(str::to_string),
        },
    );
    gravar(con, CHAVE, &todos)
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::familia::teste::{banco, ctx};

    #[test]
    fn sem_perfil_cada_um_tem_uma_cor_e_a_inicial() {
        let con = banco();
        let p = perfis(&con).unwrap();
        let ana = pessoa_json(&p, &ctx("bia"), "ana");
        let bia = pessoa_json(&p, &ctx("ana"), "bia");
        assert_eq!(ana["emoji"], Value::Null);
        assert_ne!(ana["cor"], bia["cor"]);
        // A mesma cor vista por qualquer um.
        assert_eq!(pessoa_json(&p, &ctx("ana"), "ana")["cor"], ana["cor"]);
    }

    #[test]
    fn define_o_proprio_perfil() {
        let con = banco();
        definir(&con, &ctx("ana"), Some(" 🦊 "), Some("roxo"), Some(" Aninha ")).unwrap();
        let p = perfis(&con).unwrap();
        let ana = pessoa_json(&p, &ctx("bia"), "ana");
        assert_eq!(ana["emoji"], "🦊");
        assert_eq!(ana["cor"], "#8B63D9");
        assert_eq!(ana["cor_nome"], "roxo");
        assert_eq!(ana["nome"], "Aninha");
        assert_eq!(ana["espaco"], "p-ana");
        assert_eq!(pessoa_json(&p, &ctx("ana"), "bia")["emoji"], Value::Null);
        definir(&con, &ctx("ana"), Some(""), None, None).unwrap();
        let ana = pessoa_json(&perfis(&con).unwrap(), &ctx("ana"), "ana");
        assert_eq!((&ana["emoji"], &ana["nome"]), (&Value::Null, &json!("Ana")));
    }

    #[test]
    fn cor_ou_emoji_invalido_e_erro() {
        let con = banco();
        assert_eq!(definir(&con, &ctx("ana"), None, Some("bege"), None).unwrap_err().codigo(), "argumento");
        assert_eq!(definir(&con, &ctx("ana"), Some("um texto comprido"), None, None).unwrap_err().codigo(), "argumento");
    }
}
