//! As caixinhas vinculadas (`familia:caixinhas`, no espaço da família): cada pessoa marca quais caixinhas dela podem
//! ser vinculadas; outra pessoa da família vincula uma caixinha dela a uma dessas, e as duas pessoas passam a ver o
//! saldo da outra ponta e o total. O vínculo vale para sempre: depois dele, a caixinha não deixa de ser vinculável.
//! Cada caixinha tem no máximo um vínculo. As carteiras ficam nos bancos de cada espaço; aqui só o par (espaço, id).

use std::sync::Arc;

use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::{Contexto, gravar, ler, perfil};
use crate::Estado;
use crate::acesso::Sessao;
use crate::bancos::Erro;

pub const CHAVE: &str = "familia:caixinhas";

/// Uma caixinha: o espaço e o id da carteira nele.
#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
pub struct Ponta {
    pub espaco: String,
    pub id: i64,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
pub struct Caixinhas {
    #[serde(default)]
    pub vinculaveis: Vec<Ponta>,
    #[serde(default)]
    pub vinculos: Vec<[Ponta; 2]>,
}

impl Caixinhas {
    pub fn vinculavel(&self, p: &Ponta) -> bool {
        self.vinculaveis.contains(p)
    }

    /// A outra ponta do vínculo de [p].
    pub fn par(&self, p: &Ponta) -> Option<&Ponta> {
        self.vinculos.iter().find_map(|[a, b]| {
            if a == p {
                Some(b)
            } else if b == p {
                Some(a)
            } else {
                None
            }
        })
    }

    /// Marca ou desmarca [p] como vinculável; vinculada, não desmarca mais.
    pub fn marcar(&mut self, p: Ponta, sim: bool) -> Result<(), Erro> {
        if sim {
            if !self.vinculavel(&p) {
                self.vinculaveis.push(p);
            }
            return Ok(());
        }
        if self.par(&p).is_some() {
            return Err(Erro::Negado);
        }
        self.vinculaveis.retain(|v| *v != p);
        Ok(())
    }

    /// Vincula [minha] a [outra], que precisa ser vinculável, de outro espaço e sem vínculo; [minha] também não pode
    /// ter vínculo, e passa a ser vinculável (o vínculo vale para os dois lados).
    pub fn vincular(&mut self, minha: Ponta, outra: Ponta) -> Result<(), Erro> {
        if minha.espaco == outra.espaco {
            return Err(Erro::Argumento("a outra caixinha é do mesmo espaço".into()));
        }
        if !self.vinculavel(&outra) {
            return Err(Erro::Negado);
        }
        if self.par(&minha).is_some() || self.par(&outra).is_some() {
            return Err(Erro::JaExiste("vínculo".into()));
        }
        self.marcar(minha.clone(), true)?;
        self.vinculos.push([minha, outra]);
        Ok(())
    }
}

fn texto(a: &Value, k: &str) -> Result<String, Erro> {
    a[k].as_str().filter(|s| !s.is_empty()).map(str::to_string).ok_or_else(|| Erro::Argumento(k.into()))
}

fn inteiro(a: &Value, k: &str) -> Result<i64, Erro> {
    a[k].as_i64().ok_or_else(|| Erro::Argumento(k.into()))
}

/// Os métodos `caixinhas.*` (`espaco`: o das carteiras que a tela mostra). Ler pede o espaço entre os do usuário;
/// mudar, o espaço em que ele grava.
pub fn pedido(estado: &Arc<Estado>, sessao: &Sessao, ctx: &Contexto, m: &str, a: &Value) -> Result<Value, Erro> {
    let espaco = texto(a, "espaco")?;
    if !sessao.escopos.contains(&espaco) {
        return Err(Erro::Negado);
    }
    let carteira = |p: &Ponta| estado.bancos.com(&p.espaco, |con| crate::metodos::carteiras::nome_e_saldo(con, p.id));
    let estado_ = |con: &Connection| ler::<Caixinhas>(con, CHAVE);
    // De quem é cada espaço da família, com o perfil.
    let dona = |espaco: &str, perfis: &perfil::Perfis| {
        ctx.pessoas.iter().find(|p| p.espaco.as_deref() == Some(espaco)).map(|p| perfil::pessoa_json(perfis, ctx, &p.usuario))
    };
    match m {
        "caixinhas.listar" => {
            let (c, perfis) = estado.bancos.com(&ctx.espaco, |con| Ok((estado_(con)?, perfil::perfis(con)?)))?;
            let vinculaveis: Vec<i64> = c.vinculaveis.iter().filter(|p| p.espaco == espaco).map(|p| p.id).collect();
            let mut vinculos = Vec::new();
            for p in c.vinculaveis.iter().filter(|p| p.espaco == espaco) {
                let Some(outra) = c.par(p) else { continue };
                let (Some((_, meu)), Some((nome, dela))) = (carteira(p)?, carteira(outra)?) else { continue };
                vinculos.push(json!({
                    "id": p.id,
                    "saldo": meu,
                    "outra": {"pessoa": dona(&outra.espaco, &perfis), "nome": nome, "saldo": dela},
                    "total": meu + dela,
                }));
            }
            Ok(json!({"vinculaveis": vinculaveis, "vinculos": vinculos}))
        }
        "caixinhas.disponiveis" => {
            let (c, perfis) = estado.bancos.com(&ctx.espaco, |con| Ok((estado_(con)?, perfil::perfis(con)?)))?;
            let mut v = Vec::new();
            for p in c.vinculaveis.iter().filter(|p| p.espaco != espaco && c.par(p).is_none()) {
                let Some(pessoa) = dona(&p.espaco, &perfis) else { continue };
                let Some((nome, _)) = carteira(p)? else { continue };
                v.push(json!({"espaco": p.espaco, "id": p.id, "nome": nome, "pessoa": pessoa}));
            }
            Ok(Value::Array(v))
        }
        "caixinhas.vinculavel" | "caixinhas.vincular" => {
            if !sessao.grava_em(&espaco) {
                return Err(Erro::Negado);
            }
            let minha = Ponta { espaco: espaco.clone(), id: inteiro(a, "id")? };
            if carteira(&minha)?.is_none() {
                return Err(Erro::NaoExiste(format!("carteira {}", minha.id)));
            }
            let outra = if m == "caixinhas.vincular" {
                let outra = Ponta {
                    espaco: texto(a, "outra_espaco")?,
                    id: inteiro(a, "outra_id")?,
                };
                if !ctx.pessoas.iter().any(|p| p.espaco.as_deref() == Some(outra.espaco.as_str())) {
                    return Err(Erro::Negado);
                }
                Some(outra)
            } else {
                None
            };
            let sim = a["sim"].as_bool().unwrap_or(true);
            estado.bancos.com(&ctx.espaco, |con| {
                let mut c = estado_(con)?;
                match outra {
                    Some(outra) => c.vincular(minha, outra)?,
                    None => c.marcar(minha, sim)?,
                }
                gravar(con, CHAVE, &c)
            })?;
            estado.avisos.avisar(&ctx.espaco, &["familia"]);
            Ok(Value::Null)
        }
        _ => Err(Erro::NaoExiste(m.to_string())),
    }
}

#[cfg(test)]
mod testes {
    use super::*;

    fn p(espaco: &str, id: i64) -> Ponta {
        Ponta { espaco: espaco.into(), id }
    }

    #[test]
    fn so_vincula_a_vinculavel_e_uma_vez() {
        let mut c = Caixinhas::default();
        assert_eq!(c.vincular(p("bia", 30), p("ana", 6)).unwrap_err().codigo(), "negado");
        c.marcar(p("ana", 6), true).unwrap();
        c.marcar(p("ana", 6), true).unwrap();
        assert_eq!(c.vinculaveis.len(), 1);
        c.vincular(p("bia", 30), p("ana", 6)).unwrap();
        assert_eq!(c.par(&p("ana", 6)), Some(&p("bia", 30)));
        assert_eq!(c.par(&p("bia", 30)), Some(&p("ana", 6)));
        // Quem vinculou também fica vinculável.
        assert!(c.vinculavel(&p("bia", 30)));
        assert_eq!(c.vincular(p("bia", 31), p("ana", 6)).unwrap_err().codigo(), "ja_existe");
        assert_eq!(c.vincular(p("ana", 7), p("ana", 6)).unwrap_err().codigo(), "argumento");
    }

    #[test]
    fn vinculada_nao_desmarca_mais() {
        let mut c = Caixinhas::default();
        c.marcar(p("ana", 6), true).unwrap();
        c.marcar(p("ana", 23), true).unwrap();
        c.marcar(p("ana", 23), false).unwrap();
        assert!(!c.vinculavel(&p("ana", 23)));
        c.vincular(p("bia", 30), p("ana", 6)).unwrap();
        assert_eq!(c.marcar(p("ana", 6), false).unwrap_err().codigo(), "negado");
        assert_eq!(c.marcar(p("bia", 30), false).unwrap_err().codigo(), "negado");
        assert!(c.vinculavel(&p("ana", 6)));
    }
}
