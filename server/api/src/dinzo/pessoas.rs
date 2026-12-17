//! Quem divide a assinatura da Dinzo e o que é de quem (`lib/people/people.dart`: `People`, e
//! `lib/people/person-sync.dart`: `PersonSync`), lido do JSON `pessoas` das preferências do servidor e das conexões.
//! Nada marcado é da primeira pessoa (`eu`).

use std::collections::HashMap;

use serde_json::Value;

use super::modelos::{Conexao, Conta, Investimento, Transacao};

pub const PRINCIPAL: &str = "eu";

#[derive(Debug, Clone, Default)]
pub struct Pessoas {
    /// (id, nome), a primeira pessoa primeiro.
    pub todas: Vec<(String, String)>,
    conexoes: HashMap<String, String>,
    contas: HashMap<String, String>,
    cartoes: HashMap<String, String>,
    documentos: HashMap<String, Vec<String>>,
    /// A conexão de cada conta (`ConnectionsCache`).
    conexao_da_conta: HashMap<String, String>,
}

fn mapa(j: &Value, k: &str) -> HashMap<String, String> {
    j[k].as_object()
        .map(|m| m.iter().filter_map(|(a, b)| Some((a.clone(), b.as_str()?.to_string()))).collect())
        .unwrap_or_default()
}

impl Pessoas {
    pub fn de(texto: Option<&str>, conexoes: &[Conexao]) -> Pessoas {
        let j: Value = texto.and_then(|t| serde_json::from_str(t).ok()).unwrap_or(Value::Null);
        let mut todas: Vec<(String, String)> = j["pessoas"]
            .as_array()
            .map(|l| l.iter().filter_map(|p| Some((p["id"].as_str()?.to_string(), p["nome"].as_str()?.to_string()))).collect())
            .unwrap_or_default();
        if !todas.iter().any(|(id, _)| id == PRINCIPAL) {
            todas.insert(0, (PRINCIPAL.into(), "Eu".into()));
        }
        let documentos = j["documentos"]
            .as_object()
            .map(|m| {
                m.iter()
                    .map(|(p, l)| {
                        (
                            p.clone(),
                            l.as_array()
                                .map(|l| l.iter().filter_map(|d| d.as_str().filter(|d| !d.trim().is_empty()).map(str::to_string)).collect())
                                .unwrap_or_default(),
                        )
                    })
                    .collect()
            })
            .unwrap_or_default();
        let conexao_da_conta = conexoes.iter().flat_map(|c| c.contas.iter().map(move |a| (a.clone(), c.id.clone()))).collect();
        Pessoas {
            todas,
            conexoes: mapa(&j, "conexoes"),
            contas: mapa(&j, "contas"),
            cartoes: mapa(&j, "cartoes"),
            documentos,
            conexao_da_conta,
        }
    }

    fn primeira(&self) -> &str {
        &self.todas[0].0
    }

    pub fn varias(&self) -> bool {
        self.todas.len() > 1
    }

    pub fn nome_de(&self, id: &str) -> String {
        self.todas.iter().find(|(p, _)| p == id).map(|(_, n)| n.clone()).unwrap_or_else(|| id.to_string())
    }

    pub fn documentos_de(&self, pessoa: &str) -> Vec<String> {
        self.documentos.get(pessoa).cloned().unwrap_or_default()
    }

    /// `ownerOfAccount`: marcada à mão, senão a dona da conexão, senão a primeira pessoa.
    pub fn dona_da_conta(&self, conta: Option<&str>) -> String {
        let Some(conta) = conta else { return self.primeira().to_string() };
        if let Some(p) = self.contas.get(conta) {
            return p.clone();
        }
        match self.conexao_da_conta.get(conta) {
            Some(c) => self.conexoes.get(c).cloned().unwrap_or_else(|| self.primeira().to_string()),
            None => self.primeira().to_string(),
        }
    }

    /// `ownerOfPosition`.
    pub fn dona_da_posicao(&self, inv: &Investimento) -> String {
        inv.conexao().and_then(|c| self.conexoes.get(&c).cloned()).unwrap_or_else(|| self.primeira().to_string())
    }

    /// `userOfCard`.
    pub fn usuaria_do_cartao(&self, conta: &str, final_cartao: Option<&str>) -> String {
        if let Some(p) = final_cartao.and_then(|f| self.cartoes.get(&format!("{conta}|{}", f.trim()))) {
            return p.clone();
        }
        self.dona_da_conta(Some(conta))
    }
}

/// `PersonSync`: a sincronização do espaço [principal] (a pessoa principal deste banco).
pub struct DoEspaco<'a> {
    pub pessoas: &'a Pessoas,
    pub principal: String,
    /// Os espaços que este servidor guarda (`Spaces.here`).
    pub espacos: Vec<String>,
}

impl DoEspaco<'_> {
    /// `personOf`: nenhuma para a pessoa principal.
    pub fn pessoa_de(&self, conta: Option<&str>) -> Option<String> {
        let dona = self.pessoas.dona_da_conta(conta);
        (dona != self.principal).then_some(dona)
    }

    /// `buyerNameOf`.
    pub fn compradora(&self, conta: Option<&str>, final_cartao: Option<&str>) -> Option<String> {
        let (conta, f) = (conta?, final_cartao?);
        let usuaria = self.pessoas.usuaria_do_cartao(conta, Some(f));
        (usuaria != self.pessoas.dona_da_conta(Some(conta))).then(|| self.pessoas.nome_de(&usuaria))
    }

    /// `includes`.
    pub fn inclui(&self, conta: Option<&str>) -> bool {
        !self.pessoas.varias() || self.pessoas.dona_da_conta(conta) == self.principal
    }

    /// `installSees`.
    pub fn aqui_ve(&self, conta: Option<&str>) -> bool {
        !self.pessoas.varias() || self.espacos.contains(&self.pessoas.dona_da_conta(conta))
    }

    /// `visibleTransactions`.
    pub fn transacoes_visiveis(&self, txs: Vec<Transacao>) -> Vec<Transacao> {
        txs.into_iter().filter(|t| self.inclui(Some(&t.conta))).collect()
    }

    /// `otherCardTransactions`: o que a pessoa comprou no cartão de outra.
    pub fn em_cartao_de_outra(&self, txs: &[Transacao]) -> Vec<Transacao> {
        if !self.pessoas.varias() {
            return Vec::new();
        }
        txs.iter()
            .filter(|t| {
                !t.projetada
                    && !self.inclui(Some(&t.conta))
                    && t.cartao.as_deref().is_some_and(|c| self.pessoas.usuaria_do_cartao(&t.conta, Some(c.trim())) == self.principal)
            })
            .cloned()
            .collect()
    }

    /// `peopleOf`.
    pub fn pessoas_das_contas(&self, contas: &[Conta]) -> Vec<String> {
        let mut v: Vec<String> = contas
            .iter()
            .filter(|a| !a.arquivada && self.inclui(Some(&a.id)))
            .map(|a| self.pessoas.dona_da_conta(Some(&a.id)))
            .collect();
        v.sort();
        v.dedup();
        v
    }
}

#[cfg(test)]
mod testes {
    use super::*;

    fn pessoas() -> Pessoas {
        let j = r#"{"pessoas":[{"id":"eu","nome":"Luís"},{"id":"p-1","nome":"Ana"}],"conexoes":{"con2":"p-1"},"contas":{"solta":"p-1"},"cartoes":{"card|1234":"p-1"},"documentos":{"p-1":["Ana Lima"," "]}}"#;
        let conexoes = vec![
            Conexao {
                id: "con1".into(),
                contas: vec!["nu".into()],
                ..Default::default()
            },
            Conexao {
                id: "con2".into(),
                contas: vec!["c6".into()],
                ..Default::default()
            },
        ];
        Pessoas::de(Some(j), &conexoes)
    }

    #[test]
    fn dona_pela_conta_pela_conexao_ou_a_primeira() {
        let p = pessoas();
        assert_eq!(p.dona_da_conta(Some("solta")), "p-1");
        assert_eq!(p.dona_da_conta(Some("c6")), "p-1");
        assert_eq!(p.dona_da_conta(Some("nu")), "eu");
        assert_eq!(p.dona_da_conta(Some("outra")), "eu");
        assert_eq!(p.documentos_de("p-1"), ["Ana Lima"]);
    }

    #[test]
    fn compradora_so_quando_nao_e_a_dona() {
        let p = pessoas();
        let eu = DoEspaco {
            pessoas: &p,
            principal: "eu".into(),
            espacos: vec!["eu".into(), "p-1".into()],
        };
        assert_eq!(eu.compradora(Some("card"), Some("1234")).as_deref(), Some("Ana"));
        assert_eq!(eu.compradora(Some("card"), Some("9999")), None);
        assert_eq!(eu.pessoa_de(Some("c6")).as_deref(), Some("p-1"));
        assert!(!eu.inclui(Some("c6")));
        let ana = DoEspaco {
            pessoas: &p,
            principal: "p-1".into(),
            espacos: vec!["p-1".into()],
        };
        assert!(ana.inclui(Some("c6")));
        assert_eq!(ana.pessoa_de(Some("c6")), None);
    }
}
