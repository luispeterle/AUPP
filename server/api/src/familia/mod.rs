//! A família: os usuários que dividem um espaço (de `usuarios.json`). Lembretes, lista de compras e humor do dia
//! ficam nas `space_prefs` do espaço da família, mudados só aqui, cada um numa chamada só ao banco.

use std::sync::Arc;

use chrono::{DateTime, NaiveDate, Utc};
use rusqlite::{Connection, OptionalExtension};
use serde::Serialize;
use serde::de::DeserializeOwned;
use serde_json::{Map, Value, json};

use crate::Estado;
use crate::acesso::Sessao;
use crate::bancos::Erro;

pub mod caixinhas;
pub mod compras;
pub mod humor;
pub mod lembretes;
pub mod perfil;

/// O escopo da ponte da Dinzo: não é espaço de dados.
const DINZO: &str = "dinzo";

#[derive(Clone, Debug, Serialize)]
pub struct Pessoa {
    pub usuario: String,
    pub nome: String,
    /// O espaço da pessoa (o primeiro dos escopos dela): o id dela na Dinzo (`pessoas`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub espaco: Option<String>,
}

fn escopos(usuarios: &Map<String, Value>, usuario: &str) -> Vec<String> {
    usuarios
        .get(usuario)
        .and_then(|u| u["scopes"].as_array())
        .into_iter()
        .flatten()
        .filter_map(|e| e.as_str())
        .filter(|e| *e != DINZO)
        .map(str::to_string)
        .collect()
}

/// O `global`, para quem tem; senão, o primeiro espaço do usuário que outro usuário também tem; sem nenhum, o
/// primeiro dele.
pub fn espaco_da_familia(usuarios: &Map<String, Value>, usuario: &str) -> Option<String> {
    let meus = escopos(usuarios, usuario);
    if meus.iter().any(|e| e == crate::global::GLOBAL) {
        return Some(crate::global::GLOBAL.into());
    }
    let dividido = meus.iter().find(|e| usuarios.keys().any(|o| o != usuario && escopos(usuarios, o).contains(e)));
    dividido.or(meus.first()).cloned()
}

/// Quem tem o espaço da família do usuário: ele primeiro, os outros pelo usuário.
pub fn familia(usuarios: &Map<String, Value>, usuario: &str) -> Vec<Pessoa> {
    let Some(espaco) = espaco_da_familia(usuarios, usuario) else { return Vec::new() };
    let mut outros: Vec<&String> = usuarios.keys().filter(|o| *o != usuario && escopos(usuarios, o).contains(&espaco)).collect();
    outros.sort();
    std::iter::once(usuario)
        .chain(outros.into_iter().map(String::as_str))
        .map(|u| Pessoa {
            usuario: u.to_string(),
            nome: nome(usuarios, u),
            espaco: escopos(usuarios, u).into_iter().next(),
        })
        .collect()
}

/// O `nome` do arquivo, ou o usuário com a primeira letra maiúscula.
pub fn nome(usuarios: &Map<String, Value>, usuario: &str) -> String {
    if let Some(n) = usuarios.get(usuario).and_then(|u| u["nome"].as_str()).filter(|n| !n.trim().is_empty()) {
        return n.trim().to_string();
    }
    let mut letras = usuario.chars();
    letras.next().map(|c| c.to_uppercase().chain(letras).collect()).unwrap_or_default()
}

/// O dia de hoje em São Paulo.
pub fn hoje_em(agora: DateTime<Utc>) -> NaiveDate {
    agora.with_timezone(&chrono_tz::America::Sao_Paulo).date_naive()
}

/// O JSON guardado em [chave] nas `space_prefs`; sem ele, o vazio. Ilegível é erro: gravar por cima apagaria o que
/// estava lá.
pub fn ler<T: DeserializeOwned + Default>(con: &Connection, chave: &str) -> Result<T, Erro> {
    let texto: Option<String> = con.query_row("SELECT value FROM space_prefs WHERE key = ?1", [chave], |r| r.get(0)).optional()?.flatten();
    match texto {
        None => Ok(T::default()),
        Some(t) => serde_json::from_str(&t).map_err(|e| Erro::Argumento(format!("{chave} ilegível: {e}"))),
    }
}

pub fn gravar<T: Serialize>(con: &Connection, chave: &str, valor: &T) -> Result<(), Erro> {
    let texto = serde_json::to_string(valor).expect("JSON");
    con.execute("INSERT OR REPLACE INTO space_prefs (key, value) VALUES (?1, ?2)", (chave, texto))?;
    Ok(())
}

/// Quem pede, onde fica a família dele e o dia de hoje: o que todo método da família usa.
pub struct Contexto {
    pub usuario: String,
    pub espaco: String,
    pub pessoas: Vec<Pessoa>,
    pub hoje: NaiveDate,
}

impl Contexto {
    /// Os usuários da família (ele incluído).
    pub fn usuarios(&self) -> Vec<String> {
        self.pessoas.iter().map(|p| p.usuario.clone()).collect()
    }

    /// Com o nome que cada um deu a si no perfil, no lugar do de `usuarios.json`.
    fn com_perfis(&self, perfis: &perfil::Perfis) -> Contexto {
        let pessoas = self
            .pessoas
            .iter()
            .map(|p| Pessoa {
                nome: perfis.get(&p.usuario).and_then(|x| x.nome.clone()).unwrap_or_else(|| p.nome.clone()),
                ..p.clone()
            })
            .collect();
        Contexto {
            usuario: self.usuario.clone(),
            espaco: self.espaco.clone(),
            pessoas,
            hoje: self.hoje,
        }
    }

    pub fn espaco_de(&self, usuario: &str) -> Option<String> {
        self.pessoas.iter().find(|p| p.usuario == usuario).and_then(|p| p.espaco.clone())
    }

    pub fn nome_de(&self, usuario: &str) -> String {
        self.pessoas.iter().find(|p| p.usuario == usuario).map(|p| p.nome.clone()).unwrap_or_else(|| usuario.to_string())
    }

    /// Quem pede (`perfil`, e o nome para o "Bom dia") e os outros, cada um com o emoji e a cor do perfil.
    fn pessoas_json(&self, con: &Connection) -> Result<Value, Erro> {
        let perfis = perfil::perfis(con)?;
        let outros: Vec<Value> = self
            .pessoas
            .iter()
            .filter(|p| p.usuario != self.usuario)
            .map(|p| perfil::pessoa_json(&perfis, self, &p.usuario))
            .collect();
        Ok(json!({
            "eu": self.usuario,
            "nome": self.nome_de(&self.usuario),
            "perfil": perfil::pessoa_json(&perfis, self, &self.usuario),
            "outros": outros,
        }))
    }
}

/// Os métodos `familia.*`, `lembretes.*`, `compras.*` e `humor.*`; `None` para os outros. O espaço do pedido não
/// importa: tudo fica no espaço da família de quem pede, e toda escrita avisa os aparelhos dele com `familia`.
pub async fn pedido(estado: &Arc<Estado>, sessao: &Sessao, m: &str, a: &Value) -> Option<Result<Value, Erro>> {
    let grupo = m.split('.').next().unwrap_or("");
    if !matches!(grupo, "familia" | "lembretes" | "compras" | "humor" | "caixinhas") {
        return None;
    }
    let usuarios = estado.acesso.usuarios();
    let Some(espaco) = espaco_da_familia(&usuarios, &sessao.usuario) else { return Some(Err(Erro::Negado)) };
    let ctx = Contexto {
        usuario: sessao.usuario.clone(),
        pessoas: familia(&usuarios, &sessao.usuario),
        espaco,
        hoje: hoje_em(Utc::now()),
    };
    if grupo == "caixinhas" {
        return Some(caixinhas::pedido(estado, sessao, &ctx, m, a));
    }
    let r = estado.bancos.com(&ctx.espaco.clone(), |con| chamar(con, &ctx, m, a));
    if let Ok((_, true)) = &r {
        estado.avisos.avisar(&ctx.espaco, &["familia"]);
    }
    let mut r = r.map(|(v, _)| v);
    // O card de Livros vem junto, sem deixar o crosspoint atrasar o Início.
    if m == "familia.inicio"
        && let Ok(v) = &mut r
    {
        v["livros"] = crate::livros::card(estado, &sessao.usuario, &ctx.espaco, crate::livros::TEMPO_INICIO).await;
    }
    Some(r)
}

/// A resposta e se gravou.
fn chamar(con: &mut Connection, ctx: &Contexto, m: &str, a: &Value) -> Result<(Value, bool), Erro> {
    let ctx = &ctx.com_perfis(&perfil::perfis(con)?);
    match m.split('.').next().unwrap_or("") {
        "compras" => compras::chamar(con, ctx, m, a),
        "lembretes" => lembretes::chamar(con, ctx, m, a),
        "humor" => humor::chamar(con, ctx, m, a),
        _ => match m {
            "familia.pessoas" => {
                let mut v = ctx.pessoas_json(con)?;
                v["opcoes"] = perfil::opcoes_json();
                Ok((v, false))
            }
            "familia.perfil" => perfil::definir(con, ctx, a["emoji"].as_str(), a["cor"].as_str(), a["nome"].as_str()).map(|_| (Value::Null, true)),
            "familia.inicio" => Ok((inicio(con, ctx)?, false)),
            _ => Err(Erro::NaoExiste(m.to_string())),
        },
    }
}

/// Quantos itens da lista de compras o Início mostra.
const COMPRAS_NO_INICIO: usize = 5;

/// Tudo da família que o Início mostra, num pedido só.
pub fn inicio(con: &Connection, ctx: &Contexto) -> Result<Value, Erro> {
    let todos: Vec<lembretes::Lembrete> = ler(con, lembretes::CHAVE)?;
    let (itens, mais) = compras::do_inicio(con, COMPRAS_NO_INICIO)?;
    Ok(json!({
        "pessoas": ctx.pessoas_json(con)?,
        "lembretes": lembretes::proximos(&todos, ctx),
        "humor": humor::hoje_json(con, ctx)?,
        "humores": humor::opcoes_json(),
        "compras": {"itens": itens, "mais": mais},
    }))
}

/// Um id curto e aleatório (16 dígitos hexadecimais).
pub fn novo_id() -> String {
    let mut b = [0u8; 8];
    getrandom::fill(&mut b).expect("getrandom");
    b.iter().map(|x| format!("{x:02x}")).collect()
}

/// Um banco só com `space_prefs` e o contexto de um usuário da família de teste (`ana` e `bia`).
#[cfg(test)]
pub mod teste {
    use super::*;

    pub fn banco() -> Connection {
        let con = Connection::open_in_memory().unwrap();
        con.execute_batch("CREATE TABLE space_prefs (key TEXT PRIMARY KEY, value TEXT)").unwrap();
        con
    }

    pub fn ctx(usuario: &str) -> Contexto {
        let pessoas = ["ana", "bia"].map(|u| Pessoa {
            usuario: u.into(),
            nome: nome(&Map::new(), u),
            espaco: Some(format!("p-{u}")),
        });
        Contexto {
            usuario: usuario.into(),
            espaco: "casa-x".into(),
            pessoas: pessoas.into(),
            hoje: NaiveDate::from_ymd_opt(2027, 3, 10).unwrap(),
        }
    }
}

#[cfg(test)]
mod testes {
    use super::*;

    fn usuarios() -> Map<String, Value> {
        json!({"ana": {"scopes": ["a", "casa-x", "dinzo"], "nome": "Ana"},
               "bia": {"scopes": ["casa-x"]},
               "caio": {"scopes": ["c", "dinzo"]}})
        .as_object()
        .unwrap()
        .clone()
    }

    #[test]
    fn o_espaco_da_familia_e_o_dividido() {
        assert_eq!(espaco_da_familia(&usuarios(), "ana").as_deref(), Some("casa-x"));
        assert_eq!(espaco_da_familia(&usuarios(), "bia").as_deref(), Some("casa-x"));
    }

    #[test]
    fn sozinho_fica_com_o_proprio_e_dinzo_nao_conta() {
        assert_eq!(espaco_da_familia(&usuarios(), "caio").as_deref(), Some("c"));
        assert_eq!(familia(&usuarios(), "caio").len(), 1);
        let ana = familia(&usuarios(), "ana");
        assert_eq!(ana.iter().map(|p| p.usuario.as_str()).collect::<Vec<_>>(), ["ana", "bia"]);
    }

    #[test]
    fn com_o_global_a_familia_mora_nele() {
        let u = json!({"ana": {"scopes": ["eu", "p-bia", "global"]}, "bia": {"scopes": ["p-bia", "global"]}, "caio": {"scopes": ["c"]}});
        let u = u.as_object().unwrap();
        assert_eq!(espaco_da_familia(u, "ana").as_deref(), Some("global"));
        assert_eq!(espaco_da_familia(u, "bia").as_deref(), Some("global"));
        assert_eq!(espaco_da_familia(u, "caio").as_deref(), Some("c"));
        assert_eq!(familia(u, "bia").iter().map(|p| p.usuario.as_str()).collect::<Vec<_>>(), ["bia", "ana"]);
    }

    #[test]
    fn nome_do_arquivo_ou_o_usuario_com_maiuscula() {
        assert_eq!(nome(&usuarios(), "ana"), "Ana");
        assert_eq!(nome(&usuarios(), "bia"), "Bia");
    }

    #[test]
    fn inicio_junta_tudo() {
        let con = teste::banco();
        let c = teste::ctx("ana");
        lembretes::salvar(&con, &c, &json!({"titulo": "Pagar a escola", "dia": "2027-03-12", "repetir": "nunca"})).unwrap();
        humor::definir(&con, &teste::ctx("bia"), 5, Some("feliz")).unwrap();
        for n in ["a", "b", "c", "d", "e", "f", "g", "h"] {
            compras::adicionar(&con, &c, n, None, compras::MERCADO).unwrap();
        }
        let id = compras::listar(&con, compras::MERCADO).unwrap().last().unwrap().id.clone();
        compras::marcar(&con, &id, true).unwrap();
        let v = inicio(&con, &c).unwrap();
        assert_eq!(v["lembretes"][0]["titulo"], "Pagar a escola");
        assert_eq!(v["lembretes"][0]["dias"], 2);
        assert_eq!(v["humor"], json!([{"usuario": "bia", "nome": "Bia", "carinha": 5, "emoji": "😏", "como": "Transante", "nota": "feliz", "meu": false}]));
        assert_eq!(v["humores"], humor::opcoes_json());
        assert_eq!(v["compras"]["itens"].as_array().unwrap().len(), 5);
        assert_eq!(v["compras"]["mais"], 3);
        assert_eq!(v["pessoas"]["outros"][0]["usuario"], "bia");
        // O nome de quem pede, para o "Bom dia".
        assert_eq!(v["pessoas"]["nome"], "Ana");
    }

    #[test]
    fn as_22h_em_sao_paulo_ainda_e_hoje() {
        let agora = chrono::DateTime::parse_from_rfc3339("2027-03-11T01:00:00Z").unwrap().with_timezone(&chrono::Utc);
        assert_eq!(hoje_em(agora), chrono::NaiveDate::from_ymd_opt(2027, 3, 10).unwrap());
    }
}
