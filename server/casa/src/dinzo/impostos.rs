//! O imposto de renda embutido no saldo de cada aplicação (`dinzo-taxes.dart`: `DinzoTaxes`).

use chrono::NaiveDate;

use super::modelos::Investimento;

/// A maior alíquota (`maxRate`).
pub const ALIQUOTA_MAX: f64 = 0.225;

/// A alíquota pelos dias aplicados (`rateFor`).
pub fn aliquota(dias: i64) -> f64 {
    match dias {
        ..=180 => 0.225,
        ..=360 => 0.20,
        ..=720 => 0.175,
        _ => 0.15,
    }
}

/// `PositionTax`: sem custo conhecido, só o imposto zero.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct ImpostoPosicao {
    pub custo: Option<f64>,
    pub lucro: Option<f64>,
    pub lucro_bruto: Option<f64>,
    pub imposto: f64,
    pub aliquota: f64,
    pub dias: Option<i64>,
}

/// O saldo que a Dinzo mostra já vem sem o imposto: o lucro bruto é refeito a partir do líquido (`positionTax`).
pub fn imposto_da_posicao(inv: &Investimento, hoje: NaiveDate) -> ImpostoPosicao {
    if inv.arquivado || inv.saldo <= 0.0 {
        return ImpostoPosicao::default();
    }
    let compras: Vec<_> = inv.movimentos.iter().filter(|m| m.tipo == "BUY").collect();
    let custo: f64 = compras.iter().map(|m| m.valor.unwrap_or(0.0)).sum();
    // Isento não paga; fundo já paga pelo come-cotas.
    let tributavel = inv.isento != Some(true) && inv.tipo != "MUTUAL_FUND";
    // Depósito sem histórico (cofrinho): sem lucro para refazer.
    if custo <= 0.0 {
        return ImpostoPosicao::default();
    }
    // Resgate parcial levou a sua parte do custo.
    let vendido: f64 = inv.movimentos.iter().filter(|m| m.tipo == "SELL").map(|m| m.valor.unwrap_or(0.0)).sum();
    let custo_restante = custo * inv.saldo / (inv.saldo + vendido);
    let lucro = inv.saldo - custo_restante;
    let primeira = inv.compra.clone().or_else(|| compras.iter().map(|m| m.data.clone()).min());
    let comprado = primeira.and_then(|d| NaiveDate::parse_from_str(d.get(..10).unwrap_or(&d), "%Y-%m-%d").ok());
    let dias = comprado.map(|c| (hoje - c).num_days());
    // Data desconhecida: a faixa mais alta.
    let taxa = if !tributavel { 0.0 } else { dias.map(aliquota).unwrap_or(ALIQUOTA_MAX) };
    let bruto = if lucro > 0.0 { lucro / (1.0 - taxa) } else { lucro };
    ImpostoPosicao {
        custo: Some(custo_restante),
        lucro: Some(lucro),
        lucro_bruto: Some(bruto),
        imposto: bruto - lucro,
        aliquota: taxa,
        dias,
    }
}

#[cfg(test)]
mod testes {
    use super::*;
    use crate::dinzo::modelos::{Investimento, Movimento};

    fn mov(tipo: &str, data: &str, valor: f64, liquido: Option<f64>) -> Movimento {
        Movimento {
            id: format!("{tipo}{data}{valor}"),
            tipo: tipo.into(),
            data: data.into(),
            valor: Some(valor),
            liquido,
        }
    }

    fn inv(chave: &str, tipo: &str, saldo: f64, compra: Option<&str>, movimentos: Vec<Movimento>) -> Investimento {
        Investimento {
            chave: chave.into(),
            nome: "CDB".into(),
            tipo: tipo.into(),
            saldo,
            compra: compra.map(str::to_string),
            movimentos,
            ..Default::default()
        }
    }

    fn hoje() -> NaiveDate {
        NaiveDate::from_ymd_opt(2026, 10, 12).unwrap()
    }

    /// (imposto, saldo sem custo conhecido), arredondados como o teste do Dart.
    fn estimar(lista: &[Investimento]) -> (f64, f64) {
        let (mut imposto, mut sem_custo) = (0.0, 0.0);
        for i in lista {
            let t = imposto_da_posicao(i, hoje());
            imposto += t.imposto;
            if !i.arquivado && i.saldo > 0.0 && t.custo.is_none() {
                sem_custo += i.saldo;
            }
        }
        let r = |v: f64| (v * 100.0).round() / 100.0;
        (r(imposto), r(sem_custo))
    }

    fn embutido(lucro: f64, aliquota: f64) -> f64 {
        lucro / (1.0 - aliquota) - lucro
    }

    #[test]
    fn tax_embedded_in_the_balance_by_holding_period() {
        let (imposto, sem_custo) = estimar(&[
            inv("a", "FIXED_INCOME", 10607.21, Some("2026-04-22"), vec![mov("BUY", "2026-04-22", 10000.0, None)]),
            inv("b", "FIXED_INCOME", 1100.0, Some("2025-09-07"), vec![mov("BUY", "2025-09-07", 1000.0, None)]),
        ]);
        assert!((imposto - (embutido(607.21, 0.225) + embutido(100.0, 0.175))).abs() < 0.01);
        assert_eq!(sem_custo, 0.0);
    }

    #[test]
    fn gross_value_rebuilt_from_the_net_balance() {
        let t = imposto_da_posicao(&inv("a", "FIXED_INCOME", 10607.21, Some("2026-04-22"), vec![mov("BUY", "2026-04-22", 10000.0, None)]), hoje());
        assert!((t.lucro.unwrap() - 607.21).abs() < 0.001);
        assert!((t.lucro_bruto.unwrap() - 607.21 / 0.775).abs() < 0.01);
    }

    #[test]
    fn partial_redemptions_take_their_share_of_the_cost() {
        let (imposto, _) = estimar(&[inv(
            "a",
            "FIXED_INCOME",
            500.0,
            Some("2026-09-01"),
            vec![mov("BUY", "2026-09-01", 1000.0, None), mov("SELL", "2026-10-01", 600.0, Some(590.0))],
        )]);
        assert!((imposto - embutido(500.0 - 1000.0 * 500.0 / 1100.0, 0.225)).abs() < 0.01);
    }

    #[test]
    fn positions_without_cost_history_are_reported_not_guessed() {
        let mut cofrinho = inv("c", "FIXED_INCOME", 9194.44, None, vec![]);
        cofrinho.nome = "Cofrinho".into();
        assert_eq!(estimar(&[cofrinho]), (0.0, 9194.44));
    }

    #[test]
    fn funds_come_cotas_and_exempt_products_carry_no_tax() {
        let fundo = inv("f", "MUTUAL_FUND", 4400.0, None, vec![mov("BUY", "2026-01-01", 4000.0, None)]);
        let mut lci = inv("l", "FIXED_INCOME", 1100.0, None, vec![mov("BUY", "2026-01-01", 1000.0, None)]);
        lci.isento = Some(true);
        assert_eq!(estimar(&[fundo, lci]).0, 0.0);
    }
}
