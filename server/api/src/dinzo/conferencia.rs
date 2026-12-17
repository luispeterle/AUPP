//! A conferência dos bancos: em cada conta corrente, o saldo que a Dinzo mostra menos as transações desde um dia (a
//! base) não muda de uma sincronização para outra. Mudou, e continuou igual na seguinte (não era o banco atrasado):
//! alguma transação sumiu da Dinzo, ou o saldo mexeu sem transação. A base fica no estado do espaço no servidor.

use std::collections::BTreeMap;

use chrono::NaiveDate;
use serde_json::{Value, json};

use super::modelos::{Conta, Transacao};
use super::motor::nome_do_banco;

/// A chave em `estado_espaco`.
pub const CHAVE: &str = "conferencia";

/// O que sai de uma conferência: o estado novo, uma linha por conta para o registro, e os avisos.
#[derive(Debug, Default, PartialEq)]
pub struct Conferencia {
    pub estado: String,
    pub linhas: Vec<String>,
    pub avisos: Vec<String>,
}

fn centavos(v: f64) -> f64 {
    (v * 100.0).round() / 100.0
}

fn dia_br(d: &str) -> String {
    NaiveDate::parse_from_str(d, "%Y-%m-%d").map(|d| d.format("%d/%m").to_string()).unwrap_or_else(|_| d.to_string())
}

/// O que as transações da [conta] somam desde [desde] (crédito entra, débito sai).
fn soma(transacoes: &[Transacao], conta: &str, desde: &str) -> f64 {
    transacoes
        .iter()
        .filter(|t| t.conta == conta && !t.projetada && t.data.as_str() >= desde)
        .map(|t| if t.debito() { -t.valor.abs() } else { t.valor.abs() })
        .sum()
}

/// Confere as contas correntes de [contas] (já só as do espaço) com o estado [anterior]. Uma base que saiu da janela
/// buscada ([de]) recomeça hoje; [agora] marca quando uma diferença foi vista.
pub fn conferir(anterior: Option<&str>, contas: &[&Conta], transacoes: &[Transacao], de: NaiveDate, hoje: NaiveDate, agora: &str) -> Conferencia {
    let antes: BTreeMap<String, Value> = anterior.and_then(|t| serde_json::from_str(t).ok()).unwrap_or_default();
    let (de, hoje) = (de.format("%Y-%m-%d").to_string(), hoje.format("%Y-%m-%d").to_string());
    let mut estado = BTreeMap::new();
    let mut c = Conferencia::default();
    for conta in contas.iter().filter(|c| !c.cartao() && c.tipo == "BANK" && !c.arquivada) {
        let Some(saldo) = conta.saldo else { continue };
        let nome = nome_do_banco(conta);
        let base = antes.get(&conta.id).filter(|b| b["desde"].as_str().is_some_and(|d| d >= de.as_str()));
        let Some(base) = base else {
            estado.insert(conta.id.clone(), json!({"desde": hoje, "resto": centavos(saldo - soma(transacoes, &conta.id, &hoje))}));
            c.linhas.push(format!("{nome}: conferência do saldo começa hoje ({saldo:.2})"));
            continue;
        };
        let desde = base["desde"].as_str().unwrap_or_default().to_string();
        let transacoes_desde = centavos(soma(transacoes, &conta.id, &desde));
        let diferenca = centavos(saldo - transacoes_desde - base["resto"].as_f64().unwrap_or(0.0));
        let mut nova = base.clone();
        if diferenca.abs() < 0.005 {
            nova.as_object_mut().unwrap().retain(|k, _| k == "desde" || k == "resto");
            c.linhas.push(format!("{nome}: saldo {saldo:.2} bate com as transações desde {}", dia_br(&desde)));
        } else {
            c.linhas.push(format!(
                "{nome}: saldo {saldo:.2}, mas as transações desde {} pedem {:.2}: diferença {diferenca:+.2}",
                dia_br(&desde),
                saldo - diferenca
            ));
            let vista = base["vista"].as_f64().filter(|v| (v - diferenca).abs() < 0.005);
            if vista.is_some() {
                c.avisos.push(format!(
                    "{nome} não bate: o saldo tem {diferenca:+.2} que as transações da Dinzo desde {} não explicam (visto em {}). Alguma transação sumiu ou faltou.",
                    dia_br(&desde),
                    base["vista_em"].as_str().unwrap_or(agora)
                ));
            } else {
                nova["vista"] = diferenca.into();
                nova["vista_em"] = agora.into();
            }
        }
        estado.insert(conta.id.clone(), nova);
    }
    c.estado = json!(estado).to_string();
    c
}

#[cfg(test)]
mod testes {
    use super::*;

    fn conta(saldo: f64) -> Conta {
        Conta {
            id: "corrente".into(),
            tipo: "BANK".into(),
            titulo: "Banco Exemplo".into(),
            saldo: Some(saldo),
            ..Default::default()
        }
    }

    fn tx(id: &str, data: &str, tipo: &str, valor: f64) -> Transacao {
        Transacao {
            id: id.into(),
            data: data.into(),
            tipo: tipo.into(),
            valor,
            conta: "corrente".into(),
            ..Default::default()
        }
    }

    fn dia(d: u32) -> NaiveDate {
        NaiveDate::from_ymd_opt(2026, 12, d).unwrap()
    }

    fn rodar(antes: Option<&str>, saldo: f64, txs: &[Transacao], hoje: u32) -> Conferencia {
        conferir(antes, &[&conta(saldo)], txs, dia(1), dia(hoje), &format!("{hoje:02}/12 10:00"))
    }

    #[test]
    fn a_balance_explained_by_its_transactions_matches() {
        let comeco = rodar(None, 100.0, &[tx("a", "2026-12-10", "DEBIT", 20.0)], 10);
        assert!(comeco.avisos.is_empty());
        let txs = [
            tx("a", "2026-12-10", "DEBIT", 20.0),
            tx("b", "2026-12-11", "DEBIT", 30.0),
            tx("c", "2026-12-12", "CREDIT", 5.5),
        ];
        let depois = rodar(Some(&comeco.estado), 75.5, &txs, 12);
        assert!(depois.avisos.is_empty(), "{depois:?}");
        assert!(depois.linhas[0].contains("bate"), "{depois:?}");
    }

    #[test]
    fn a_transaction_gone_from_the_dinzo_is_warned_once_it_stays_gone() {
        let comeco = rodar(None, 1000.0, &[], 10);
        let com_pix = [tx("pix", "2026-12-11", "DEBIT", 500.0)];
        let antes = rodar(Some(&comeco.estado), 500.0, &com_pix, 11);
        assert!(antes.linhas[0].contains("bate"));
        // O pix sumiu da Dinzo; o banco continua sem os 500.
        let primeira = rodar(Some(&antes.estado), 500.0, &[], 12);
        assert!(primeira.avisos.is_empty(), "o banco pode estar só atrasado: {primeira:?}");
        assert!(primeira.linhas[0].contains("-500.00"), "{primeira:?}");
        let segunda = rodar(Some(&primeira.estado), 500.0, &[], 12);
        assert_eq!(segunda.avisos.len(), 1, "{segunda:?}");
        assert!(segunda.avisos[0].contains("-500.00") && segunda.avisos[0].contains("10/12"), "{segunda:?}");
    }

    #[test]
    fn a_delay_that_settles_never_warns() {
        let comeco = rodar(None, 100.0, &[], 10);
        // O saldo já caiu, a transação ainda não veio.
        let atrasado = rodar(Some(&comeco.estado), 60.0, &[], 11);
        assert!(atrasado.avisos.is_empty());
        let chegou = rodar(Some(&atrasado.estado), 60.0, &[tx("x", "2026-12-11", "DEBIT", 40.0)], 11);
        assert!(chegou.avisos.is_empty());
        assert!(chegou.linhas[0].contains("bate"), "{chegou:?}");
        assert!(!chegou.estado.contains("vista"), "{}", chegou.estado);
    }

    #[test]
    fn a_base_that_left_the_window_starts_again() {
        let velha = json!({"corrente": {"desde": "2026-10-01", "resto": 999.0, "vista": 1.0, "vista_em": "x"}}).to_string();
        let c = rodar(Some(&velha), 50.0, &[], 12);
        assert!(c.avisos.is_empty());
        assert!(c.linhas[0].contains("começa hoje"), "{c:?}");
        let estado: Value = serde_json::from_str(&c.estado).unwrap();
        assert_eq!(estado["corrente"], json!({"desde": "2026-12-12", "resto": 50.0}));
    }

    #[test]
    fn cards_and_projected_transactions_stay_out() {
        let cartao = Conta {
            id: "cartao".into(),
            tipo: "CREDIT".into(),
            saldo: Some(300.0),
            ..Default::default()
        };
        let comeco = conferir(None, &[&conta(100.0), &cartao], &[], dia(1), dia(10), "10/12");
        assert_eq!(comeco.linhas.len(), 1);
        let futura = Transacao {
            projetada: true,
            ..tx("f", "2026-12-20", "DEBIT", 70.0)
        };
        let depois = rodar(Some(&comeco.estado), 100.0, &[futura], 11);
        assert!(depois.linhas[0].contains("bate"), "{depois:?}");
    }
}
